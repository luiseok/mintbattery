#include "USBBridge.h"

#include <libimobiledevice/diagnostics_relay.h>
#include <libimobiledevice/libimobiledevice.h>
#include <libimobiledevice/lockdown.h>
#include <plist/plist.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

static const char *const LABEL = "MintBattery";

// A device answers with some 20 KB. Limits what we pass on, not the memory that the libraries need
// while they receive and parse an answer.
static const uint32_t MAX_LENGTH = 1024 * 1024;

// From <openssl/crypto.h>, which is not among the headers we build.
int OPENSSL_init_crypto(uint64_t options, const void *settings);
static const uint64_t OPENSSL_INIT_NO_ATEXIT = 0x00080000;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static bool prepared = false;                               // both guarded by `lock`
static idevice_subscription_context_t subscription = NULL;  // never freed

// libusbmuxd sets some global values without a lock when it is first used. So the first request
// is made here alone, and nothing else is done before one has succeeded.
static bool prepare(void) {
    pthread_mutex_lock(&lock);
    if (!prepared) {
        // Whoever starts the app could send us to another server. Other threads may be reading the
        // environment, so it is better to remove this at the start of `main`, as our app does.
        if (getenv("USBMUXD_SOCKET_ADDRESS")) unsetenv("USBMUXD_SOCKET_ADDRESS");
        // A read that hangs may still be using OpenSSL when the app quits.
        OPENSSL_init_crypto(OPENSSL_INIT_NO_ATEXIT, NULL);
        char **udids = NULL;
        int count = 0;
        prepared = idevice_get_device_list(&udids, &count) == IDEVICE_E_SUCCESS;
        idevice_device_list_free(udids);
    }
    bool result = prepared;
    pthread_mutex_unlock(&lock);
    return result;
}

// MARK: - Devices

static idevice_t new_handle(const char *udid, uint32_t *connection) {
    idevice_t handle = NULL;
    if (idevice_new_with_options(&handle, udid, IDEVICE_LOOKUP_USBMUX) != IDEVICE_E_SUCCESS) return NULL;
    if (idevice_get_handle(handle, connection) != IDEVICE_E_SUCCESS) {
        idevice_free(handle);
        return NULL;
    }
    return handle;
}

bool mb_usb_list(mb_usb_attachment_t **list, size_t *count) {
    *list = NULL;
    *count = 0;
    if (!prepare()) return false;
    char **udids = NULL;
    int found = 0;
    if (idevice_get_device_list(&udids, &found) != IDEVICE_E_SUCCESS) return false;

    mb_usb_attachment_t *attachments = calloc((size_t)found + 1, sizeof(*attachments));
    if (attachments) {
        for (int i = 0; i < found; i++) {
            mb_usb_attachment_t *attachment = &attachments[*count];
            // One that cannot be opened was unplugged since.
            idevice_t handle = new_handle(udids[i], &attachment->connection);
            if (!handle) continue;
            idevice_free(handle);
            if (strlcpy(attachment->udid, udids[i], sizeof(attachment->udid)) < sizeof(attachment->udid)) ++*count;
        }
        *list = attachments;
    }
    idevice_device_list_free(udids);
    return attachments != NULL;
}

mb_usb_device_t *mb_usb_open(const char *udid, uint32_t connection) {
    if (!prepare()) return NULL;
    uint32_t current = 0;
    idevice_t handle = new_handle(udid, &current);
    if (!handle) return NULL;
    if (current == connection) return handle;
    idevice_free(handle);
    return NULL;
}

void mb_usb_close(mb_usb_device_t *device) {
    if (device) idevice_free(device);
}

// MARK: - Reading

static mb_usb_result_t result_of(lockdownd_error_t error) {
    switch (error) {
        case LOCKDOWN_E_SUCCESS:
            return MB_USB_OK;
        case LOCKDOWN_E_PASSWORD_PROTECTED:
        case LOCKDOWN_E_PAIRING_DIALOG_RESPONSE_PENDING:
        case LOCKDOWN_E_INVALID_HOST_ID:    // the device has forgotten this computer
            return MB_USB_NEEDS_TRUST;
        case LOCKDOWN_E_USER_DENIED_PAIRING:
            return MB_USB_TRUST_DENIED;
        default:
            return MB_USB_FAILED;
    }
}

// The library pairs only if this computer has no pair record. If it has one that the device has
// forgotten, the device is asked here. The record is replaced only after the device says that the
// user agreed.
static lockdownd_error_t begin_session(idevice_t handle, lockdownd_client_t *lockdown) {
    lockdownd_error_t error = lockdownd_client_new_with_handshake(handle, lockdown, LABEL);
    if (error != LOCKDOWN_E_INVALID_HOST_ID) return error;

    lockdownd_client_t client = NULL;
    error = lockdownd_client_new(handle, &client, LABEL);
    if (error != LOCKDOWN_E_SUCCESS) return error;
    error = lockdownd_pair(client, NULL);
    lockdownd_client_free(client);
    return error == LOCKDOWN_E_SUCCESS ? lockdownd_client_new_with_handshake(handle, lockdown, LABEL) : error;
}

// Adds a value to `values`. That the device does not have it or may not tell it is no error. After
// one without an answer nothing more may be asked: a late answer would be taken for that to the next
// question.
static lockdownd_error_t read_value(lockdownd_client_t lockdown, const char *domain, const char *key, plist_t values) {
    plist_t value = NULL;
    lockdownd_error_t error = lockdownd_get_value(lockdown, domain, key, &value);
    // It can succeed without a value.
    if (value && error == LOCKDOWN_E_SUCCESS) {
        plist_dict_set_item(values, key, value);
        return error;
    }
    plist_free(value);
    return error == LOCKDOWN_E_MISSING_VALUE || error == LOCKDOWN_E_GET_PROHIBITED ? LOCKDOWN_E_SUCCESS : error;
}

static mb_usb_result_t read_identity(lockdownd_client_t lockdown, plist_t identity) {
    static const char *const keys[] = {"DeviceName", "ProductType", "ProductVersion", "SerialNumber"};
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++) {
        lockdownd_error_t error = read_value(lockdown, NULL, keys[i], identity);
        if (error != LOCKDOWN_E_SUCCESS) return result_of(error);
    }
    return MB_USB_OK;
}

static plist_t properties_in(plist_t found) {
    plist_t properties = found ? plist_dict_get_item(found, "IORegistry") : NULL;
    return properties ? properties : found;     // some versions leave out this level
}

// Adds the properties of `entry` to `answer`, if the device has any. Returns false if it did not
// answer: a late answer would be taken for that to the next question.
static bool read_entry(diagnostics_relay_client_t diagnostics, const char *entry, plist_t answer, const char *key) {
    plist_t found = NULL;
    diagnostics_relay_error_t error = diagnostics_relay_query_ioregistry_entry(diagnostics, entry, NULL, &found);
    plist_t properties = properties_in(found);
    if (properties && plist_dict_get_size(properties) > 0) {
        plist_dict_set_item(answer, key, plist_copy(properties));
    }
    plist_free(found);
    return error != DIAGNOSTICS_RELAY_E_PLIST_ERROR && error != DIAGNOSTICS_RELAY_E_MUX_ERROR;
}

static bool read_battery(diagnostics_relay_client_t diagnostics, plist_t answer) {
    if (!read_entry(diagnostics, "AppleSmartBattery", answer, "Battery")) return false;
    if (!plist_dict_get_item(answer, "Battery")
        && !read_entry(diagnostics, "AppleARMPMUCharger", answer, "Battery")) return false;
    if (!read_entry(diagnostics, "AppleSmartBatteryPack", answer, "BatteryPack")) return false;
    // A question that could not be sent looks as if there were no battery.
    diagnostics_relay_error_t error = diagnostics_relay_goodbye(diagnostics);
    return plist_dict_get_item(answer, "Battery") || error == DIAGNOSTICS_RELAY_E_SUCCESS;
}

static mb_usb_result_t read_device(idevice_t handle, plist_t answer) {
    lockdownd_client_t lockdown = NULL;
    mb_usb_result_t result = result_of(begin_session(handle, &lockdown));
    if (result != MB_USB_OK) return result;

    lockdownd_service_descriptor_t service = NULL;
    plist_t identity = plist_new_dict();
    plist_dict_set_item(answer, "Identity", identity);      // frees it with `answer`
    result = read_identity(lockdown, identity);
    if (result == MB_USB_OK) {
        result = result_of(lockdownd_start_service(lockdown, DIAGNOSTICS_RELAY_SERVICE_NAME, &service));
    }
    if (result == MB_USB_OK) {
        diagnostics_relay_client_t diagnostics = NULL;
        result = MB_USB_FAILED;
        if (diagnostics_relay_client_new(handle, service, &diagnostics) == DIAGNOSTICS_RELAY_E_SUCCESS) {
            if (read_battery(diagnostics, answer)) result = MB_USB_OK;
            diagnostics_relay_client_free(diagnostics);
        }
    }
    if (service) lockdownd_service_descriptor_free(service);
    lockdownd_client_free(lockdown);
    return result;
}

static void copy_text(plist_t from, const char *key, plist_t to, const char *new_key) {
    plist_t text = from ? plist_dict_get_item(from, key) : NULL;
    if (text && plist_get_node_type(text) == PLIST_STRING) plist_dict_set_item(to, new_key, plist_copy(text));
}

// The answer also has serial numbers, so only what we need is taken from it.
static void read_storage(diagnostics_relay_client_t diagnostics, plist_t details) {
    plist_t found = NULL;
    diagnostics_relay_query_ioregistry_entry(diagnostics, NULL, "IONVMeController", &found);
    plist_t properties = properties_in(found);
    if (properties) {
        copy_text(properties, "Model Number", details, "Model");
        copy_text(plist_dict_get_item(properties, "Controller Characteristics"), "vendor-name", details, "Manufacturer");
    }
    plist_free(found);
}

// Whether the device answered, if only with an error. Each question without an answer costs the
// time limit of the library, so none follows.
static bool has_answered(lockdownd_error_t error) {
    return error != LOCKDOWN_E_PLIST_ERROR && error != LOCKDOWN_E_MUX_ERROR && error != LOCKDOWN_E_SSL_ERROR
        && error != LOCKDOWN_E_RECEIVE_TIMEOUT;
}

// `details` has what was read until something went wrong.
static mb_usb_result_t read_details(idevice_t handle, plist_t details) {
    lockdownd_client_t lockdown = NULL;
    // Not `begin_session`: from iOS 7 on, a device that has forgotten this computer does not ask again.
    mb_usb_result_t result = result_of(lockdownd_client_new_with_handshake(handle, &lockdown, LABEL));
    if (result != MB_USB_OK) return result;

    lockdownd_service_descriptor_t service = NULL;
    diagnostics_relay_client_t diagnostics = NULL;
    if (has_answered(read_value(lockdown, NULL, "TelephonyCapability", details))
        && has_answered(read_value(lockdown, "com.apple.disk_usage", "TotalDiskCapacity", details))
        && lockdownd_start_service(lockdown, DIAGNOSTICS_RELAY_SERVICE_NAME, &service) == LOCKDOWN_E_SUCCESS
        && diagnostics_relay_client_new(handle, service, &diagnostics) == DIAGNOSTICS_RELAY_E_SUCCESS) {
        read_storage(diagnostics, details);
        diagnostics_relay_client_free(diagnostics);
    }
    if (service) lockdownd_service_descriptor_free(service);
    lockdownd_client_free(lockdown);
    return MB_USB_OK;
}

static mb_usb_result_t read_as_xml(
    mb_usb_result_t (*read)(idevice_t, plist_t), mb_usb_device_t *device, char **xml, size_t *length
) {
    *xml = NULL;
    *length = 0;
    plist_t answer = plist_new_dict();
    mb_usb_result_t result = read(device, answer);
    if (result == MB_USB_OK) {
        char *text = NULL;
        uint32_t text_length = 0;
        // A binary property list would hide its real size, because it holds equal strings only once.
        if (plist_to_xml(answer, &text, &text_length) == PLIST_ERR_SUCCESS && text && text_length <= MAX_LENGTH) {
            *xml = text;
            *length = text_length;
        } else {
            plist_mem_free(text);
            result = MB_USB_FAILED;
        }
    }
    plist_free(answer);
    return result;
}

mb_usb_result_t mb_usb_read(mb_usb_device_t *device, char **xml, size_t *length) {
    return read_as_xml(read_device, device, xml, length);
}

mb_usb_result_t mb_usb_read_details(mb_usb_device_t *device, char **xml, size_t *length) {
    return read_as_xml(read_details, device, xml, length);
}

void mb_usb_free(void *memory) {
    plist_mem_free(memory);     // the same as free()
}

// MARK: - Watching

static void forward(const idevice_event_t *event, void *callback) {
    (void)event;
    ((void (*)(void))callback)();
}

// libusbmuxd is not safe against a second subscription or an end of the first one while events
// arrive. So there is one, and it stays.
bool mb_usb_watch(void (*callback)(void)) {
    if (!prepare()) return false;
    pthread_mutex_lock(&lock);
    if (!subscription && idevice_events_subscribe(&subscription, forward, (void *)callback) != IDEVICE_E_SUCCESS) {
        subscription = NULL;
    }
    bool result = subscription != NULL;
    pthread_mutex_unlock(&lock);
    return result;
}

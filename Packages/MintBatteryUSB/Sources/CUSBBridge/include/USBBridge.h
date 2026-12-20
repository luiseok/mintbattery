#ifndef USB_BRIDGE_H
#define USB_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// All calls block. Different devices may be read at the same time, but a device must not be used
// by two threads at once. The first call must end before another begins; see `prepare`.

typedef enum {
    MB_USB_OK,
    MB_USB_NEEDS_TRUST,     // locked, or the user has not yet decided whether to trust this computer
    MB_USB_TRUST_DENIED,    // the user decided against it; reading again could ask again
    MB_USB_FAILED,
} mb_usb_result_t;

typedef struct {
    char udid[64];
    uint32_t connection;    // differs each time the device is plugged in
} mb_usb_attachment_t;

typedef struct idevice_private mb_usb_device_t;     // the handle of the library

/// Lists the devices connected by cable. Asks only this Mac, not the devices. Returns false if
/// the list cannot be read. Free `*list` with `mb_usb_free`.
bool mb_usb_list(mb_usb_attachment_t **list, size_t *count);

/// Opens a device without talking to it yet. NULL if it is no longer attached in this way.
mb_usb_device_t *mb_usb_open(const char *udid, uint32_t connection);
void mb_usb_close(mb_usb_device_t *device);

/// Reads what the device says about itself and its battery, as an XML property list with the
/// dictionaries Identity, Battery and BatteryPack; the last two can be missing. Only after
/// MB_USB_OK, `*xml` has `*length` bytes that `mb_usb_free` frees. They are not always valid
/// UTF-8, because the library passes on what the device sent. A device that does not know this
/// computer asks its user whether to trust it.
mb_usb_result_t mb_usb_read(mb_usb_device_t *device, char **xml, size_t *length);

/// Reads what does not change and what the battery counts without: TelephonyCapability,
/// TotalDiskCapacity, and Model and Manufacturer of the storage. Any of them can be missing. It is
/// apart from `mb_usb_read`, because a device that does not answer holds it up. `*xml` is as there.
mb_usb_result_t mb_usb_read_details(mb_usb_device_t *device, char **xml, size_t *length);

void mb_usb_free(void *memory);

/// Calls `callback` from another thread whenever a device is plugged in or unplugged, for as long
/// as the app runs. Only the first callback counts. Returns false if that does not work (yet).
bool mb_usb_watch(void (*callback)(void));

#endif

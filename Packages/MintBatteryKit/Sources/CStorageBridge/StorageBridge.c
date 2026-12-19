#include "StorageBridge.h"

#include <string.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>

// NVMe reports data units of 1000 * 512 bytes.
static const uint64_t kDataUnitBytes = 512000ULL;

uint64_t mb_nvme_counter(const uint64_t counter[2]) {
    return counter[1] != 0 ? UINT64_MAX : counter[0];
}

uint64_t mb_nvme_data_units_to_bytes(const uint64_t units[2]) {
    uint64_t n = mb_nvme_counter(units);
    return n > UINT64_MAX / kDataUnitBytes ? UINT64_MAX : n * kDataUnitBytes;
}

// Copies a CFString into dst (always terminated), trimming the space padding
// IOKit leaves on fixed-width identify fields. Returns silently on any problem.
static void copyTrimmed(CFTypeRef value, char *dst, size_t dstSize) {
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return;
    char buf[128];
    if (!CFStringGetCString((CFStringRef)value, buf, sizeof(buf), kCFStringEncodingUTF8)) return;
    size_t len = strnlen(buf, sizeof(buf));
    while (len > 0 && buf[len - 1] == ' ') buf[--len] = '\0';
    // strlcpy bounds the copy and terminates; an over-long name is truncated.
    strlcpy(dst, buf, dstSize);
}

static void readIdentity(io_service_t service, mb_nvme_smart *out) {
    CFTypeRef model = IORegistryEntrySearchCFProperty(
        service, kIOServicePlane, CFSTR("Model Number"), kCFAllocatorDefault,
        kIORegistryIterateRecursively | kIORegistryIterateParents);
    if (model) {
        copyTrimmed(model, out->modelName, sizeof(out->modelName));
        CFRelease(model);
    }

    CFTypeRef characteristics = IORegistryEntrySearchCFProperty(
        service, kIOServicePlane, CFSTR("Controller Characteristics"), kCFAllocatorDefault,
        kIORegistryIterateRecursively | kIORegistryIterateParents);
    if (characteristics) {
        if (CFGetTypeID(characteristics) == CFDictionaryGetTypeID()) {
            copyTrimmed(CFDictionaryGetValue((CFDictionaryRef)characteristics, CFSTR("vendor-name")),
                        out->manufacturer, sizeof(out->manufacturer));
        }
        CFRelease(characteristics);
    }
}

static int isInternal(io_service_t service) {
    CFTypeRef props = IORegistryEntryCreateCFProperty(
        service, CFSTR("Protocol Characteristics"), kCFAllocatorDefault, 0);
    if (!props) return 0;
    int internal = 0;
    if (CFGetTypeID(props) == CFDictionaryGetTypeID()) {
        CFTypeRef where = CFDictionaryGetValue((CFDictionaryRef)props, CFSTR("Physical Interconnect Location"));
        internal = where && CFGetTypeID(where) == CFStringGetTypeID()
            && CFEqual(where, CFSTR("Internal"));
    }
    CFRelease(props);
    return internal;
}

static int readFromService(io_service_t service, mb_nvme_smart *out) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(service, kIONVMeSMARTUserClientTypeID,
                                          kIOCFPlugInInterfaceID, &plugin, &score) != KERN_SUCCESS
        || !plugin) {
        return 0;
    }

    int ok = 0;
    IONVMeSMARTInterface **smart = NULL;
    HRESULT hr = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
                                           (LPVOID *)&smart);
    if (hr == S_OK && smart) {
        NVMeSMARTData data;
        memset(&data, 0, sizeof(data));
        if ((*smart)->SMARTReadData(smart, &data) == kIOReturnSuccess) {
            // Copy out of the packed struct before use.
            uint64_t read[2] = {data.DATA_UNITS_READ[0], data.DATA_UNITS_READ[1]};
            uint64_t written[2] = {data.DATA_UNITS_WRITTEN[0], data.DATA_UNITS_WRITTEN[1]};
            uint64_t cycles[2] = {data.POWER_CYCLES[0], data.POWER_CYCLES[1]};
            uint64_t hours[2] = {data.POWER_ON_HOURS[0], data.POWER_ON_HOURS[1]};
            out->bytesRead = mb_nvme_data_units_to_bytes(read);
            out->bytesWritten = mb_nvme_data_units_to_bytes(written);
            out->powerCycles = mb_nvme_counter(cycles);
            out->powerOnHours = mb_nvme_counter(hours);
            out->percentageUsed = data.PERCENTAGE_USED;
            readIdentity(service, out);
            ok = 1;
        }
        (*smart)->Release(smart);
    }
    IODestroyPlugInInterface(plugin);
    return ok;
}

int mb_read_internal_nvme_smart(mb_nvme_smart *out) {
    if (!out) return 0;
    memset(out, 0, sizeof(*out));

    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDevice"),
                                     &iterator) != KERN_SUCCESS) {
        return 0;
    }

    int ok = 0;
    io_service_t service;
    while (!ok && (service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
        if (isInternal(service)) ok = readFromService(service, out);
        IOObjectRelease(service);
        if (!ok) memset(out, 0, sizeof(*out)); // never leave a partial fill behind
    }
    IOObjectRelease(iterator);
    return ok;
}

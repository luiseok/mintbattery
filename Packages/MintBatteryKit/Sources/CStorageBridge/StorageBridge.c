#include "StorageBridge.h"

#include <pthread.h>
#include <string.h>
#include <unistd.h>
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

void mb_copy_name(const char *src, char *dst, size_t dstSize) {
    if (dstSize == 0) return;
    while (*src == ' ') src++;
    size_t len = strlen(src);
    while (len > 0 && src[len - 1] == ' ') len--;
    if (len > dstSize - 1) {
        len = dstSize - 1;
        while (len > 0 && ((unsigned char)src[len] & 0xC0) == 0x80) len--;
    }
    memcpy(dst, src, len);
    dst[len] = '\0';
}

// Copies a CFString into dst; anything unexpected leaves dst untouched.
static void copyTrimmed(CFTypeRef value, char *dst, size_t dstSize) {
    if (!value || CFGetTypeID(value) != CFStringGetTypeID()) return;
    char buf[128];
    if (!CFStringGetCString((CFStringRef)value, buf, sizeof(buf), kCFStringEncodingUTF8)) return;
    mb_copy_name(buf, dst, dstSize);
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
            // This dictionary also holds an identifier equal to the serial
            // number; only the vendor name is taken, the rest is discarded.
            copyTrimmed(CFDictionaryGetValue((CFDictionaryRef)characteristics, CFSTR("vendor-name")),
                        out->manufacturer, sizeof(out->manufacturer));
        }
        CFRelease(characteristics);
    }
}

enum { kNotInternal = 0, kInternalOther = 1, kBuiltIn = 2 };

// The built-in SSD on Apple silicon is the internal device on "Apple Fabric".
static int classify(io_service_t service) {
    CFTypeRef props = IORegistryEntryCreateCFProperty(
        service, CFSTR("Protocol Characteristics"), kCFAllocatorDefault, 0);
    if (!props) return kNotInternal;
    int kind = kNotInternal;
    if (CFGetTypeID(props) == CFDictionaryGetTypeID()) {
        CFTypeRef where = CFDictionaryGetValue((CFDictionaryRef)props, CFSTR("Physical Interconnect Location"));
        CFTypeRef bus = CFDictionaryGetValue((CFDictionaryRef)props, CFSTR("Physical Interconnect"));
        if (where && CFGetTypeID(where) == CFStringGetTypeID() && CFEqual(where, CFSTR("Internal"))) {
            kind = (bus && CFGetTypeID(bus) == CFStringGetTypeID() && CFEqual(bus, CFSTR("Apple Fabric")))
                ? kBuiltIn : kInternalOther;
        }
    }
    CFRelease(props);
    return kind;
}

// Returns kIOReturnSuccess when `out` was filled; otherwise the failure code.
static IOReturn readFromService(io_service_t service, mb_nvme_smart *out) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn rc = IOCreatePlugInInterfaceForService(service, kIONVMeSMARTUserClientTypeID,
                                                    kIOCFPlugInInterfaceID, &plugin, &score);
    if (rc != kIOReturnSuccess || !plugin) return rc != kIOReturnSuccess ? rc : kIOReturnError;

    rc = kIOReturnError;
    IONVMeSMARTInterface **smart = NULL;
    HRESULT hr = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
                                           (LPVOID *)&smart);
    if (hr == S_OK && smart) {
        NVMeSMARTData data;
        memset(&data, 0, sizeof(data));
        rc = (*smart)->SMARTReadData(smart, &data);
        if (rc == kIOReturnSuccess) {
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
        }
        (*smart)->Release(smart);
    }
    IODestroyPlugInInterface(plugin);
    return rc;
}

// macOS allows one open SMART client per drive, so a concurrent reader (even
// another process) can get NoResources; retry only that, briefly.
static int readWithRetry(io_service_t service, mb_nvme_smart *out) {
    for (int attempt = 1; attempt <= 5; attempt++) {
        IOReturn rc = readFromService(service, out);
        if (rc == kIOReturnSuccess) return 1;
        memset(out, 0, sizeof(*out)); // never leave a partial fill behind
        if (rc != kIOReturnNoResources) return 0;
        if (attempt < 5) usleep(50000);
    }
    return 0;
}

static pthread_mutex_t gReadLock = PTHREAD_MUTEX_INITIALIZER;

int mb_read_internal_nvme_smart(mb_nvme_smart *out) {
    if (!out) return 0;
    memset(out, 0, sizeof(*out));

    pthread_mutex_lock(&gReadLock);
    io_iterator_t iterator = IO_OBJECT_NULL;
    int ok = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDevice"),
                                     &iterator) == KERN_SUCCESS) {
        // Pass 1: the built-in SSD (a failure there is final). Pass 2: any other internal drive.
        for (int want = kBuiltIn; want >= kInternalOther && !ok; want--) {
            IOIteratorReset(iterator);
            io_service_t service;
            int decided = 0;
            while (!decided && (service = IOIteratorNext(iterator)) != IO_OBJECT_NULL) {
                int kind = classify(service);
                if (want == kBuiltIn ? kind == kBuiltIn : kind != kNotInternal) {
                    ok = readWithRetry(service, out);
                    decided = want == kBuiltIn || ok;
                }
                IOObjectRelease(service);
            }
            if (decided && !ok) break;
        }
        IOObjectRelease(iterator);
    }
    pthread_mutex_unlock(&gReadLock);
    return ok;
}

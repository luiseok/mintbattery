#ifndef MB_STORAGE_BRIDGE_H
#define MB_STORAGE_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

/// Lifetime SMART counters of the internal NVMe SSD. Byte counts are already
/// converted from NVMe data units. The drive's serial number is never
/// returned, stored or logged.
typedef struct {
    uint64_t bytesRead;
    uint64_t bytesWritten;
    uint64_t powerCycles;
    uint64_t powerOnHours;
    uint32_t percentageUsed;  // raw NVMe value; may exceed 100
    char     modelName[64];   // NUL-terminated; empty when unknown
    char     manufacturer[64];
} mb_nvme_smart;

/// Fills `out` and returns 1 on success. On any failure `out` is all zero and
/// the result is 0. Needs no special privileges. Reads are serialized and may
/// block for a fraction of a second, so keep them off the main thread.
/// Prefers the built-in "Apple Fabric" SSD; if it exists but cannot be read the
/// result is 0 rather than another drive.
int mb_read_internal_nvme_smart(mb_nvme_smart *out);

/// A 128-bit little-endian counter (low word first), saturated to UINT64_MAX.
uint64_t mb_nvme_counter(const uint64_t counter[2]);

/// A 128-bit data-unit counter (512,000 bytes per unit) as bytes, saturated to UINT64_MAX.
uint64_t mb_nvme_data_units_to_bytes(const uint64_t units[2]);

/// Copies `src` trimmed of surrounding spaces into `dst` (size > 0), always
/// terminated, truncating at a UTF-8 character boundary.
void mb_copy_name(const char *src, char *dst, size_t dstSize);

#endif

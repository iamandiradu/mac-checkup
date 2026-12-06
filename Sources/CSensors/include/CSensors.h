// CSensors: thin C bridge to private macOS sensor APIs (IOReport, IOHIDEventSystem, AppleSMC).
// Everything returns plain CoreFoundation containers so the Swift side needs no private types.
#ifndef CSENSORS_H
#define CSENSORS_H

#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>
#include <stdbool.h>

CF_ASSUME_NONNULL_BEGIN

// ---- IOReport -------------------------------------------------------------
typedef struct CSIOReport CSIOReport;

/// Subscribes to "Energy Model" (all), "CPU Stats"/"CPU Core Performance States" and
/// "GPU Stats"/"GPU Performance States". NULL when unavailable.
CSIOReport *_Nullable csior_create(void);
void csior_destroy(CSIOReport *r);
/// Raw cumulative sample. Keep it and pass two of them to csior_delta.
CFDictionaryRef _Nullable csior_sample(CSIOReport *r) CF_RETURNS_RETAINED;
/// Array of dictionaries: group, subgroup, channel, unit (strings), then either
/// "value" (CFNumber int64, simple channels) or "states" (array of {name, residency}).
CFArrayRef _Nullable csior_delta(CFDictionaryRef prev, CFDictionaryRef cur) CF_RETURNS_RETAINED;
/// Channel inventory (group, subgroup, channel, unit) of ALL channels on this Mac. Slow; developer panel only.
CFArrayRef _Nullable csior_copy_all_channel_names(void) CF_RETURNS_RETAINED;

// ---- IOHID temperature sensors -------------------------------------------
/// Array of {name: CFString, value: CFNumber double (Celsius)}. Empty array when none.
CFArrayRef cshid_copy_temperatures(void) CF_RETURNS_RETAINED;

// ---- AppleSMC -------------------------------------------------------------
typedef struct {
    uint32_t key;       // four-char code
    uint32_t type;      // four-char code, e.g. 'flt ', 'ui8 '
    uint32_t size;      // number of valid bytes
    uint8_t bytes[32];
} CSSMCValue;

/// Opens the AppleSMC user client. Returns 0 on failure.
uint32_t cssmc_open(void);
void cssmc_close(uint32_t conn);
/// Reads one key. Returns true on success.
bool cssmc_read(uint32_t conn, uint32_t key, CSSMCValue *out);
/// Key at index (0 ..< #KEY). Returns 0 on failure.
uint32_t cssmc_key_at_index(uint32_t conn, uint32_t index);
/// Writes a key (needs root; returns false otherwise).
bool cssmc_write(uint32_t conn, uint32_t key, const uint8_t *bytes, uint32_t size);

CF_ASSUME_NONNULL_END
#endif

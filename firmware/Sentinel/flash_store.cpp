/*
 * flash_store.cpp
 *
 * NVS/Preferences implementation for Project Sentinel persistent storage.
 * See flash_store.h for API documentation and security notes.
 *
 * Implementation notes:
 *   - Preferences::putULong64 / getULong64 store a uint64_t as 8 NVS bytes.
 *   - Requires Arduino-ESP32 core ≥ 2.0 for 64-bit Preferences support.
 *   - The valid magic (0xA5) is written LAST to ensure atomicity on power loss.
 *   - If power is lost between writing seed/enckey and writing valid, the
 *     record is invalid on next boot and provisioning repeats safely.
 */

#include "provisioning/flash_store.h"
#include <Preferences.h>
#include <Arduino.h>

static Preferences prefs;

bool flash_load(uint64_t *seed_out, uint64_t *enckey_out)
{
    *seed_out   = 0;
    *enckey_out = 0;

    if (!prefs.begin(FS_NAMESPACE, /*readOnly=*/true)) {
        Serial.println("[NVS] ERROR: cannot open namespace for reading.");
        return false;
    }

    uint8_t valid_flag = prefs.getUChar(FS_KEY_VALID, 0x00);
    if (valid_flag != FS_VALID_MAGIC) {
        prefs.end();
        return false;
    }

    *seed_out   = prefs.getULong64(FS_KEY_SEED,  0ULL);
    *enckey_out = prefs.getULong64(FS_KEY_ECKEY, 0ULL);
    prefs.end();

    /* Extra sanity: seed and enckey must not both be zero (degenerate case) */
    if (*seed_out == 0 && *enckey_out == 0) {
        Serial.println("[NVS] WARNING: stored values are all-zero — treating as invalid.");
        *seed_out   = 0;
        *enckey_out = 0;
        return false;
    }

    return true;
}

bool flash_save(uint64_t seed, uint64_t enckey)
{
    if (!prefs.begin(FS_NAMESPACE, /*readOnly=*/false)) {
        Serial.println("[NVS] ERROR: cannot open namespace for writing.");
        return false;
    }

    /* Step 1: clear valid flag first (defensive — ensures no half-written record appears valid) */
    prefs.putUChar(FS_KEY_VALID, 0x00);

    /* Step 2: write data */
    size_t w1 = prefs.putULong64(FS_KEY_SEED,  seed);
    size_t w2 = prefs.putULong64(FS_KEY_ECKEY, enckey);

    if (w1 == 0 || w2 == 0) {
        Serial.println("[NVS] ERROR: data write failed.");
        prefs.end();
        return false;
    }

    /* Step 3: verify by reading back */
    uint64_t check_seed   = prefs.getULong64(FS_KEY_SEED,  ~seed);
    uint64_t check_enckey = prefs.getULong64(FS_KEY_ECKEY, ~enckey);

    if (check_seed != seed || check_enckey != enckey) {
        Serial.println("[NVS] ERROR: readback verification failed — NOT marking valid.");
        prefs.end();
        return false;
    }

    /* Step 4: mark valid ONLY after successful write + verify */
    size_t w3 = prefs.putUChar(FS_KEY_VALID, FS_VALID_MAGIC);
    prefs.end();

    if (w3 == 0) {
        Serial.println("[NVS] ERROR: failed to write valid flag.");
        return false;
    }

    return true;
}

void flash_clear(void)
{
    if (!prefs.begin(FS_NAMESPACE, /*readOnly=*/false)) return;
    prefs.putUChar(FS_KEY_VALID, 0x00);
    prefs.end();
    Serial.println("[NVS] Provisioning record cleared.");
}

bool flash_is_provisioned(void)
{
    if (!prefs.begin(FS_NAMESPACE, /*readOnly=*/true)) return false;
    uint8_t v = prefs.getUChar(FS_KEY_VALID, 0x00);
    prefs.end();
    return (v == FS_VALID_MAGIC);
}

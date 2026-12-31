/*
 * flash_store.h
 *
 * NVS/Preferences-based persistent storage for Project Sentinel.
 *
 * Storage layout:
 *   namespace  : "sentinel"
 *   key "valid": uint8_t,  0xA5 = provisioned; absent or 0 = not provisioned
 *   key "seed" : uint64_t, 8-byte noise seed (MSB-first interpretation)
 *   key "eckey": uint64_t, 8-byte encrypted model key
 *
 * Atomicity guarantee:
 *   The "valid" key is written LAST, after seed and enckey are confirmed.
 *   If power is lost between writing seed/enckey and writing valid, the
 *   record is treated as invalid on the next boot and provisioning can be
 *   repeated safely.
 *
 * Security note (DOCUMENTED LIMITATION):
 *   NVS stores data in plaintext internal flash.  Anyone with physical access
 *   and a flash reader can extract both seed and enckey and recover the
 *   plaintext model key by XOR.  To mitigate this for deployment, enable
 *   ESP32 Flash Encryption via the ESP-IDF security settings.  NVS alone
 *   does NOT provide hardware-backed secrecy.  This is not a bug fix target
 *   for this firmware version — it is a documented property.
 *
 *   The plaintext model key is NEVER stored in NVS.
 */

#ifndef FLASH_STORE_H
#define FLASH_STORE_H

#include <stdint.h>
#include <stdbool.h>

/* -------------------------------------------------------------------------
 * NVS address constants — keep in sync with flash_store.cpp
 * ------------------------------------------------------------------------- */
#define FS_NAMESPACE "sentinel"
#define FS_KEY_VALID "valid"
#define FS_KEY_SEED  "seed"
#define FS_KEY_ECKEY "eckey"
#define FS_VALID_MAGIC 0xA5u

/* -------------------------------------------------------------------------
 * API
 * ------------------------------------------------------------------------- */

/*
 * flash_load() — load noise seed and encrypted key from NVS.
 *
 * seed_out  : receives the 8-byte noise seed as a uint64_t (MSB-first)
 * enckey_out: receives the 8-byte encrypted model key as a uint64_t
 *
 * Returns true  if a valid provisioning record exists.
 * Returns false if no record found, record is invalid, or NVS read fails.
 *
 * On false return, seed_out and enckey_out are set to 0.
 */
bool flash_load(uint64_t *seed_out, uint64_t *enckey_out);

/*
 * flash_save() — atomically write noise seed and encrypted key to NVS.
 *
 * seed  : 64-bit noise seed
 * enckey: 64-bit encrypted model key
 *
 * Write order: seed → enckey → valid=0xA5
 * If any write fails, valid is NOT set and the function returns false.
 *
 * Returns true on success, false on any NVS error.
 *
 * Note: calling flash_save() while a valid record already exists REPLACES it.
 * This is intentional — a new KEY command is allowed to reprovision.
 */
bool flash_save(uint64_t seed, uint64_t enckey);

/*
 * flash_clear() — erase the provisioning record.
 * Removes the valid flag; subsequent flash_load() will return false.
 * Useful for testing and factory reset.
 */
void flash_clear(void);

/*
 * flash_is_provisioned() — quick check without reading full data.
 * Returns true if the valid magic is present in NVS.
 */
bool flash_is_provisioned(void);

#endif /* FLASH_STORE_H */

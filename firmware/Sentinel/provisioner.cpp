/*
 * provisioner.cpp
 *
 * Implementation of the M2 provisioning coordinator.
 * See provisioner.h for documentation.
 */

#include "provisioning/provisioner.h"
#include "provisioning/flash_store.h"
#include "entropy/entropy_conditioner.h"
#include "entropy/entropy_source.h"
#include "crypto/chaotic_keystream.h"

#include <Arduino.h>
#include <string.h>

ProvisionResult provisioner_run_fresh(uint64_t  model_key,
                                      uint64_t *seed_out,
                                      uint64_t *enckey_out)
{
    *seed_out   = 0;
    *enckey_out = 0;

    /* Step 1: Always acquire fresh physical noise from TRNG */
    ConditionerDiag diag;
    uint8_t seed_bytes[8] = {0};

    bool ok = entropy_conditioner_collect(seed_bytes, &diag);
    if (!ok) {
        return PROV_ERR_ENTROPY;
    }

    *seed_out = ck_bytes_msb_to_u64(seed_bytes);

    /* Step 2: Generate chaotic keystream and encrypt model key */
    uint8_t key_bytes[8];
    uint8_t enc_bytes[8];
    ck_u64_to_bytes_msb(model_key, key_bytes);
    ck_xor_key(*seed_out, key_bytes, enc_bytes);
    *enckey_out = ck_bytes_msb_to_u64(enc_bytes);

    /* Step 3: Persist to NVS (atomic write -> verify -> valid flag) */
    if (!flash_save(*seed_out, *enckey_out)) {
        *seed_out   = 0;
        *enckey_out = 0;
        return PROV_ERR_NVS;
    }

    /* Silent on success: keys appear ONLY in STATUS per firmware requirements */
    return PROV_OK;
}

ProvisionResult provisioner_run(uint64_t  model_key,
                                uint64_t *seed_out,
                                uint64_t *enckey_out)
{
    *seed_out   = 0;
    *enckey_out = 0;

    uint64_t existing_seed   = 0;
    uint64_t existing_enckey = 0;

    bool have_seed = flash_load(&existing_seed, &existing_enckey);

    if (have_seed) {
        *seed_out = existing_seed;
        uint8_t key_bytes[8];
        uint8_t enc_bytes[8];
        ck_u64_to_bytes_msb(model_key, key_bytes);
        ck_xor_key(*seed_out, key_bytes, enc_bytes);
        *enckey_out = ck_bytes_msb_to_u64(enc_bytes);

        if (!flash_save(*seed_out, *enckey_out)) {
            *seed_out   = 0;
            *enckey_out = 0;
            return PROV_ERR_NVS;
        }
        return PROV_OK;
    }

    return provisioner_run_fresh(model_key, seed_out, enckey_out);
}

/*
 * provisioner.h
 *
 * Provisioning coordinator for Project Sentinel.
 *
 * Orchestrates the M2 provisioning sequence:
 *   1. Acquire physical noise from TRNG via entropy_conditioner.
 *   2. Generate 8-byte chaotic keystream from noise seed.
 *   3. XOR model key with keystream -> encrypted key.
 *   4. Write seed and encrypted key to NVS (atomic write -> verify -> valid flag).
 *   5. Return results to caller for FPGA link staging.
 *
 * provisioner_run_fresh() always takes fresh TRNG noise (used on KEY and rotation).
 * provisioner_run() reuses existing NVS seed if valid (backward compatibility).
 */

#ifndef PROVISIONER_H
#define PROVISIONER_H

#include <stdint.h>
#include <stdbool.h>

typedef enum {
    PROV_OK           = 0,   /* success                                      */
    PROV_ERR_ENTROPY  = 1,   /* entropy acquisition failed (timeout/stuck)   */
    PROV_ERR_NVS      = 2,   /* NVS write or verification failed             */
    PROV_ERR_INTERNAL = 3,   /* unexpected internal error                    */
} ProvisionResult;

/*
 * provisioner_run_fresh() — execute provisioning with ALWAYS FRESH noise.
 *
 * model_key : the 64-bit plaintext model key (in RAM only, NOT stored in NVS).
 * seed_out  : on PROV_OK, receives the new noise seed that was generated.
 * enckey_out: on PROV_OK, receives the new encrypted key (model_key XOR keystream).
 *
 * Returns PROV_OK on success, PROV_ERR_* on failure.
 * On failure, seed_out and enckey_out are set to 0.
 * Silent on success (keys are NOT printed).
 */
ProvisionResult provisioner_run_fresh(uint64_t  model_key,
                                      uint64_t *seed_out,
                                      uint64_t *enckey_out);

/*
 * provisioner_run() — execute provisioning (reuses existing NVS seed if valid).
 */
ProvisionResult provisioner_run(uint64_t  model_key,
                                uint64_t *seed_out,
                                uint64_t *enckey_out);

#endif /* PROVISIONER_H */

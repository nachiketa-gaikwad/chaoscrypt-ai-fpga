/*
 * entropy_conditioner.cpp
 *
 * Von Neumann debiasing with MSB-first bit packing.
 * See entropy_conditioner.h for algorithm and limitation documentation.
 *
 * Bit ordering (critical — do not change):
 *   accepted bit 0  →  seed[0] bit 7  (MSB of first byte)
 *   accepted bit 7  →  seed[0] bit 0  (LSB of first byte)
 *   accepted bit 8  →  seed[1] bit 7
 *   ...
 *   accepted bit 63 →  seed[7] bit 0
 *
 * The resulting 8-byte array, interpreted as big-endian, is the 64-bit seed.
 * E.g. bits 01 23 45 67 89 AB CD EF → seed = 0x0123456789ABCDEF.
 *
 * Do NOT:
 *   - Pack the first accepted bit into bit 0 (LSB) of the first byte.
 *   - Reverse the byte order.
 *   - Reverse bits within bytes.
 *   - Use the same index for both raw sample order and accepted bit order.
 */

#include "entropy/entropy_conditioner.h"
#include "entropy/entropy_source.h"
#include <Arduino.h>
#include <string.h>

bool entropy_conditioner_collect(uint8_t seed_out[8], ConditionerDiag *diag)
{
    uint32_t t0 = millis();

    /* Initialise diagnostics */
    ConditionerDiag local_diag = {0, 0, 0, 0, 0, 0, 0, 0, false};

    /* Clear output buffer */
    memset(seed_out, 0, 8);

    uint32_t accepted = 0;   /* number of accepted output bits so far */

    while (accepted < CONDITIONER_BITS) {

        /* Timeout check */
        if (local_diag.pairs >= CONDITIONER_PAIR_LIMIT) {
            local_diag.timed_out   = true;
            local_diag.duration_ms = millis() - t0;
            if (diag) *diag = local_diag;
            return false;
        }

        /* Consume one non-overlapping pair */
        uint8_t b0 = entropy_source_read_bit();
        uint8_t b1 = entropy_source_read_bit();
        local_diag.raw_bits += 2;
        local_diag.pairs++;

        if (b0 == 0 && b1 == 0) {
            local_diag.pairs_00++;
            /* Discard */
        } else if (b0 == 1 && b1 == 1) {
            local_diag.pairs_11++;
            /* Discard */
        } else {
            /* Accepted pair: output bit is the FIRST bit of the pair (b0) */
            uint8_t out_bit;
            if (b0 == 0 && b1 == 1) {
                local_diag.pairs_01++;
                out_bit = 0;
            } else {   /* b0 == 1 && b1 == 0 */
                local_diag.pairs_10++;
                out_bit = 1;
            }

            /*
             * Pack MSB-first:
             *   accepted bit 0 → byte 0, bit 7 (highest bit)
             *   accepted bit 1 → byte 0, bit 6
             *   ...
             *   accepted bit i → byte[i/8], bit (7 - i%8)
             */
            if (out_bit) {
                seed_out[accepted / 8] |= (uint8_t)(1U << (7 - (accepted % 8)));
            }
            accepted++;
        }
    }

    local_diag.bits_accepted = accepted;
    local_diag.duration_ms   = millis() - t0;

    if (diag) *diag = local_diag;
    return true;
}

/*
 * entropy_conditioner.h
 *
 * Von Neumann debiasing and MSB-first bit packing.
 *
 * Algorithm:
 *   Consume raw bits from entropy_source in non-overlapping pairs.
 *   Pair   Action
 *   0 0    Discard
 *   1 1    Discard
 *   0 1    Accept, output bit = 0
 *   1 0    Accept, output bit = 1
 *
 * Continue until 64 accepted bits have been collected.
 * Pack bits MSB-first into eight bytes:
 *   accepted bit 0  → seed[0] bit 7
 *   accepted bit 1  → seed[0] bit 6
 *   ...
 *   accepted bit 7  → seed[0] bit 0
 *   accepted bit 8  → seed[1] bit 7
 *   ...
 *   accepted bit 63 → seed[7] bit 0
 *
 * Equivalent C:
 *   if (accepted_bit[i]) seed[i/8] |= (1U << (7 - (i%8)));
 *
 * Limitations (documented, not hidden):
 *   - Von Neumann debiasing removes first-order bias (equal 0/1 probability)
 *     but does NOT remove serial correlations or higher-order dependences.
 *   - It does NOT guarantee that output bits are independent or uniform.
 *   - It is NOT a substitute for full entropy characterisation (NIST SP 800-90B).
 *   - If the source is stuck (constant 0 or constant 1), only 00 or 11 pairs
 *     are produced.  All pairs are discarded and the function times out.
 *     No synthetic bits are ever inserted.
 *   - Bias in the raw source reduces throughput: a 70/30 source produces
 *     accepted bits at ~42% of the raw pair rate.
 */

#ifndef ENTROPY_CONDITIONER_H
#define ENTROPY_CONDITIONER_H

#include <stdint.h>
#include <stdbool.h>

/* Number of accepted bits required to produce one seed */
#define CONDITIONER_BITS 64

/* Maximum raw pairs to consume before declaring a timeout.
 * At Von Neumann efficiency ~25% for a 50/50 source, 64 accepted bits
 * require ~256 pairs (512 raw bits) on average.
 * 8000 pairs (16000 raw bits) provides a comfortable 31× margin.
 * Increase if the source is known to be heavily biased. */
#define CONDITIONER_PAIR_LIMIT 8000UL

/* -------------------------------------------------------------------------
 * Diagnostics — populated by entropy_conditioner_collect(), printed to USB
 * serial only.  Never used in the UART protocol path.
 * ------------------------------------------------------------------------- */
typedef struct {
    uint32_t raw_bits;      /* total raw bits consumed (2 × pairs)          */
    uint32_t pairs;         /* total pairs processed                         */
    uint32_t pairs_00;      /* discarded (0,0) pairs                         */
    uint32_t pairs_11;      /* discarded (1,1) pairs                         */
    uint32_t pairs_01;      /* accepted (0,1) → output 0                     */
    uint32_t pairs_10;      /* accepted (1,0) → output 1                     */
    uint32_t bits_accepted; /* should equal CONDITIONER_BITS on success       */
    uint32_t duration_ms;   /* wall-clock time in milliseconds               */
    bool     timed_out;     /* true if CONDITIONER_PAIR_LIMIT was reached     */
} ConditionerDiag;

/* -------------------------------------------------------------------------
 * API
 * ------------------------------------------------------------------------- */

/*
 * entropy_conditioner_collect() — produce one 64-bit seed via Von Neumann.
 *
 * seed_out : 8-byte output array, packed MSB-first.
 * diag     : optional diagnostics output (pass NULL to skip).
 *
 * Returns true on success (64 accepted bits packed into seed_out).
 * Returns false on timeout (source stuck or too slow; seed_out is undefined).
 *
 * Thread safety: not thread-safe.  Call only from one task at a time.
 */
bool entropy_conditioner_collect(uint8_t seed_out[8], ConditionerDiag *diag);

#endif /* ENTROPY_CONDITIONER_H */

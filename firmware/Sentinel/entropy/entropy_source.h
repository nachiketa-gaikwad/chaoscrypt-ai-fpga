/*
 * entropy_source.h
 *
 * Raw physical entropy acquisition interface.
 *
 * Current implementation: digitalRead() on GPIO27 (comparator output from the
 * reverse-biased transistor noise source).
 *
 * This interface deliberately hides all hardware details. To replace the
 * sampling mechanism (e.g., switch to ADC, external SPI RNG, or a different
 * GPIO), only entropy_source.cpp needs to change.
 *
 * Limitations:
 *   - No claim is made about the entropy rate or distribution of the raw bits.
 *   - Sampling at a fixed software rate introduces timing jitter effects.
 *   - Von Neumann debiasing (in entropy_conditioner) removes first-order bias
 *     but does NOT prove cryptographic independence of the output.
 *   - NIST SP 800-22 or SP 800-90B analysis must be performed separately.
 */

#ifndef ENTROPY_SOURCE_H
#define ENTROPY_SOURCE_H

#include <stdint.h>
#include <stdbool.h>

/* GPIO connected to the comparator digital output */
#define ENTROPY_GPIO 27

/* Delay between successive digitalRead() calls, in microseconds.
 * Default 100 µs → ~10 kHz raw sample rate.
 * Adjust based on physical noise source bandwidth characterisation.
 * Faster sampling does NOT improve entropy if the noise bandwidth is limited. */
#define ENTROPY_SAMPLE_DELAY_US 100

/* Maximum raw bits to attempt before giving up.
 * Default: 128,000 raw samples.  At 100 µs each → up to ~12.8 s.
 * In practice the Von Neumann efficiency determines how many raw bits
 * are needed to produce 64 accepted bits. */
#define ENTROPY_RAW_LIMIT 128000UL

/* -------------------------------------------------------------------------
 * Diagnostics structure — populated by entropy_source_collect()
 * for logging and reporting only. Never used in the protocol path.
 * ------------------------------------------------------------------------- */
typedef struct {
    uint32_t raw_samples;       /* total digitalRead() calls made          */
    uint32_t duration_ms;       /* wall-clock time for the acquisition (ms)*/
    bool     timed_out;         /* true if limit reached before completion */
} EntropySourceDiag;

/* -------------------------------------------------------------------------
 * API
 * ------------------------------------------------------------------------- */

/*
 * entropy_source_init() — configure GPIO pin direction.
 * Call once during setup().
 */
void entropy_source_init(void);

/*
 * entropy_source_read_bit() — sample one raw bit from the hardware.
 * Returns 0 or 1.
 *
 * This is the only hardware-specific call in the entropy pipeline.
 * The conditioner calls this repeatedly; it must not block or delay
 * longer than ENTROPY_SAMPLE_DELAY_US.
 */
uint8_t entropy_source_read_bit(void);

/*
 * entropy_source_collect() — acquire exactly n_bits raw bits into buf[].
 *
 * buf    : output array, one bit per element (values 0 or 1)
 * n_bits : number of raw bits to acquire (must be ≤ ENTROPY_RAW_LIMIT)
 * diag   : optional diagnostics output (pass NULL to skip)
 *
 * Returns true if n_bits bits were acquired before ENTROPY_RAW_LIMIT.
 * Returns false on timeout (diag->timed_out will be set).
 *
 * Note: this function is provided as a convenience for testing.
 * The normal acquisition path goes through entropy_conditioner_collect().
 */
bool entropy_source_collect(uint8_t *buf, uint32_t n_bits,
                             EntropySourceDiag *diag);

#endif /* ENTROPY_SOURCE_H */

/*
 * entropy_source.cpp
 *
 * Hardware-specific raw entropy acquisition for the ESP32.
 * Reads from GPIO27 (comparator output of the reverse-biased transistor noise
 * source, after analog amplification).
 *
 * To replace the sampling hardware, only this file needs to change.
 * The entropy_conditioner and all upstream modules are unaffected.
 */

#include "entropy/entropy_source.h"
#include <Arduino.h>

void entropy_source_init(void)
{
    pinMode(ENTROPY_GPIO, INPUT);
    /* No pull-up/pull-down — the comparator drives the line actively. */
}

uint8_t entropy_source_read_bit(void)
{
    uint8_t b = (uint8_t)digitalRead(ENTROPY_GPIO);
    delayMicroseconds(ENTROPY_SAMPLE_DELAY_US);
    return b;
}

bool entropy_source_collect(uint8_t *buf, uint32_t n_bits,
                             EntropySourceDiag *diag)
{
    uint32_t t0 = millis();

    if (diag) {
        diag->raw_samples  = 0;
        diag->duration_ms  = 0;
        diag->timed_out    = false;
    }

    for (uint32_t i = 0; i < n_bits; i++) {
        if (i >= ENTROPY_RAW_LIMIT) {
            if (diag) {
                diag->raw_samples = i;
                diag->duration_ms = millis() - t0;
                diag->timed_out   = true;
            }
            return false;
        }
        buf[i] = entropy_source_read_bit();
    }

    if (diag) {
        diag->raw_samples = n_bits;
        diag->duration_ms = millis() - t0;
        diag->timed_out   = false;
    }

    return true;
}

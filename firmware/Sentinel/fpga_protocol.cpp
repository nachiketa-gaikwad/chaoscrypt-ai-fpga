/*
 * fpga_protocol.cpp
 *
 * Implementation of the FPGA UART responder (protocol v2).
 * Implements the pending/active swap rule for 60 s key rotation.
 */

#include "communication/fpga_protocol.h"
#include "crypto/chaotic_keystream.h"

#include <string.h>

#ifdef DEBUG_FPGA_PROTOCOL
#  ifdef ARDUINO
#    include <Arduino.h>
#    define LOG(fmt, ...) Serial.printf("[FPGA] " fmt "\r\n", ##__VA_ARGS__)
#  else
#    include <stdio.h>
#    define LOG(fmt, ...) printf("[FPGA] " fmt "\n", ##__VA_ARGS__)
#  endif
#else
#  define LOG(fmt, ...) do {} while (0)
#endif

// ---------------------------------------------------------------------------
// Internal helpers
// ---------------------------------------------------------------------------

static void build_pair_frames(uint8_t out_key[10], uint8_t out_noise[10],
                              uint64_t enc_key, uint64_t noise_seed)
{
    uint8_t key_bytes[8], noise_bytes[8];
    ck_u64_to_bytes_msb(enc_key,    key_bytes);
    ck_u64_to_bytes_msb(noise_seed, noise_bytes);
    ck_build_frame(CK_TAG_KEY,   key_bytes,   out_key);
    ck_build_frame(CK_TAG_NOISE, noise_bytes, out_noise);
}

static void reset_counters(fpga_link_t *L)
{
    L->key_acked     = 0;
    L->noise_acked   = 0;
    L->naks          = 0;
    L->last_sent_tag = 0x00;
}

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

void link_init(fpga_link_t *L,
               uint64_t     enc_key,
               uint64_t     noise_seed,
               fpga_tx_fn   tx)
{
    L->tx          = tx;
    L->provisioned = true;
    L->has_pending = false;
    reset_counters(L);
    build_pair_frames(L->key_frame, L->noise_frame, enc_key, noise_seed);
    memset(L->pending_key_frame,   0, 10);
    memset(L->pending_noise_frame, 0, 10);
}

void link_init_frames(fpga_link_t  *L,
                      const uint8_t key_frame[10],
                      const uint8_t noise_frame[10],
                      fpga_tx_fn    tx)
{
    L->tx          = tx;
    L->provisioned = true;
    L->has_pending = false;
    reset_counters(L);
    memcpy(L->key_frame,   key_frame,   10);
    memcpy(L->noise_frame, noise_frame, 10);
    memset(L->pending_key_frame,   0, 10);
    memset(L->pending_noise_frame, 0, 10);
}

void link_init_unprov(fpga_link_t *L, fpga_tx_fn tx)
{
    L->tx          = tx;
    L->provisioned = false;
    L->has_pending = false;
    reset_counters(L);
    memset(L->key_frame,           0, 10);
    memset(L->noise_frame,         0, 10);
    memset(L->pending_key_frame,   0, 10);
    memset(L->pending_noise_frame, 0, 10);
}

void link_update(fpga_link_t *L, uint64_t enc_key, uint64_t noise_seed)
{
    build_pair_frames(L->key_frame, L->noise_frame, enc_key, noise_seed);
    L->provisioned = true;
    L->has_pending = false;
}

void link_stage_pending(fpga_link_t *L, uint64_t enc_key, uint64_t noise_seed)
{
    build_pair_frames(L->pending_key_frame, L->pending_noise_frame, enc_key, noise_seed);
    L->has_pending = true;
    L->provisioned = true;
}

int link_on_byte(fpga_link_t *L, uint8_t b)
{
    switch (b) {

        case 0x4B:   /* FPGA requests encrypted key frame */
            LOG("RX 0x4B — key request");
            /* Swap rule: if a rotated pair is staged, activate it atomically at 0x4B */
            if (L->has_pending) {
                memcpy(L->key_frame,   L->pending_key_frame,   10);
                memcpy(L->noise_frame, L->pending_noise_frame, 10);
                L->has_pending   = false;
                L->last_sent_tag = 0x00;
            }
            if (!L->provisioned) {
                LOG("WARNING: not provisioned — cannot respond to 0x4B");
                return 1;   /* recognised, but no TX */
            }
            L->tx(L->key_frame, 10);
            L->last_sent_tag = 0x4B;
            return 1;

        case 0x4E:   /* FPGA requests noise seed frame */
            LOG("RX 0x4E — noise request");
            if (!L->provisioned) {
                LOG("WARNING: not provisioned — cannot respond to 0x4E");
                return 1;
            }
            /* 0x4E always answers with the noise frame paired with the active key frame */
            L->tx(L->noise_frame, 10);
            L->last_sent_tag = 0x4E;
            return 1;

        case 0x06:   /* ACK */
            if (L->last_sent_tag == 0x4B) {
                L->key_acked = 1;
                LOG("RX 0x06 ACK — key delivery confirmed");
            } else if (L->last_sent_tag == 0x4E) {
                L->noise_acked = 1;
                LOG("RX 0x06 ACK — noise delivery confirmed");
            }
            L->last_sent_tag = 0x00;   /* consume */
            return 1;

        case 0x15:   /* NAK */
            L->naks++;
            LOG("RX 0x15 NAK (naks=%d)", L->naks);
            return 1;

        default:
            /* Unknown byte — ignore per spec */
            return 0;
    }
}

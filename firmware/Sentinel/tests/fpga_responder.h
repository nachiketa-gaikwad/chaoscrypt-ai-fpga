/*
 * fpga_responder.h
 *
 * PC-side shim that makes test_chaotic_keystream.c build against the
 * chaotic_keystream.h reference implementation, updated with key rotation
 * and pending/active swap rule support.
 */

#ifndef FPGA_RESPONDER_H
#define FPGA_RESPONDER_H

#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include "chaotic_keystream.h"

typedef void (*fpga_tx_fn)(const uint8_t *data, size_t n);

typedef struct {
    uint8_t    key_frame[10];    /* active 10-byte key   response frame */
    uint8_t    noise_frame[10];  /* active 10-byte noise response frame */
    fpga_tx_fn tx;               /* transmit callback                   */
    int        key_acked;        /* 1 if key   frame was followed by ACK*/
    int        noise_acked;      /* 1 if noise frame was followed by ACK*/
    int        naks;             /* total NAK (0x15) count              */
    uint8_t    last_sent_tag;    /* tag of most recent frame TX         */
    int        provisioned;      /* 1 if provisioned, 0 otherwise       */

    /* Pending rotation staging */
    uint8_t    pending_key_frame[10];   /* staged 10-byte key frame     */
    uint8_t    pending_noise_frame[10]; /* staged 10-byte noise frame   */
    int        has_pending;             /* 1 if a pending pair is staged*/
} fpga_link_t;

/*
 * link_init() — build both 10-byte frames from enc_key and noise_seed.
 * Resets all delivery counters and clears pending status.
 */
static inline void link_init(fpga_link_t *L,
                             uint64_t     enc_key,
                             uint64_t     noise_seed,
                             fpga_tx_fn   tx)
{
    L->tx            = tx;
    L->key_acked     = 0;
    L->noise_acked   = 0;
    L->naks          = 0;
    L->last_sent_tag = 0x00;
    L->provisioned   = 1;
    L->has_pending   = 0;

    uint8_t key_bytes[8], noise_bytes[8];
    ck_u64_to_bytes_msb(enc_key,    key_bytes);
    ck_u64_to_bytes_msb(noise_seed, noise_bytes);
    ck_build_frame(CK_TAG_KEY,   key_bytes,   L->key_frame);
    ck_build_frame(CK_TAG_NOISE, noise_bytes, L->noise_frame);
    memset(L->pending_key_frame, 0, 10);
    memset(L->pending_noise_frame, 0, 10);
}

static inline void link_init_unprov(fpga_link_t *L, fpga_tx_fn tx)
{
    L->tx            = tx;
    L->key_acked     = 0;
    L->noise_acked   = 0;
    L->naks          = 0;
    L->last_sent_tag = 0x00;
    L->provisioned   = 0;
    L->has_pending   = 0;
    memset(L->key_frame, 0, 10);
    memset(L->noise_frame, 0, 10);
    memset(L->pending_key_frame, 0, 10);
    memset(L->pending_noise_frame, 0, 10);
}

/*
 * link_stage_pending() — stage a new key/noise pair without disrupting
 * an ongoing handshake. The pending pair becomes active only when a 0x4B arrives.
 */
static inline void link_stage_pending(fpga_link_t *L,
                                      uint64_t     enc_key,
                                      uint64_t     noise_seed)
{
    uint8_t key_bytes[8], noise_bytes[8];
    ck_u64_to_bytes_msb(enc_key,    key_bytes);
    ck_u64_to_bytes_msb(noise_seed, noise_bytes);
    ck_build_frame(CK_TAG_KEY,   key_bytes,   L->pending_key_frame);
    ck_build_frame(CK_TAG_NOISE, noise_bytes, L->pending_noise_frame);
    L->has_pending   = 1;
    L->provisioned   = 1;
}

/*
 * link_on_byte() — process one received byte.
 * Swap rule: on 0x4B, promote pending -> active before sending key frame.
 * 0x4E always answers with the noise frame paired with the active key frame.
 */
static inline int link_on_byte(fpga_link_t *L, uint8_t b)
{
    switch (b) {
        case 0x4B:
            if (L->has_pending) {
                memcpy(L->key_frame,   L->pending_key_frame,   10);
                memcpy(L->noise_frame, L->pending_noise_frame, 10);
                L->has_pending   = 0;
                L->last_sent_tag = 0x00;
            }
            if (!L->provisioned) return 1;
            if (L->tx) L->tx(L->key_frame, 10);
            L->last_sent_tag = 0x4B;
            return 1;

        case 0x4E:
            if (!L->provisioned) return 1;
            if (L->tx) L->tx(L->noise_frame, 10);
            L->last_sent_tag = 0x4E;
            return 1;

        case 0x06:
            if      (L->last_sent_tag == 0x4B) L->key_acked   = 1;
            else if (L->last_sent_tag == 0x4E) L->noise_acked = 1;
            L->last_sent_tag = 0x00;
            return 1;

        case 0x15:
            L->naks++;
            return 1;

        default:
            return 0;
    }
}

#endif /* FPGA_RESPONDER_H */

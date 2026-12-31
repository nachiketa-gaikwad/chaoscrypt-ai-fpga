/*
 * fpga_protocol.h
 *
 * FPGA UART responder — protocol v2 with automatic key rotation and swap rule.
 *
 * Protocol (byte-exact):
 *   FPGA -> ESP  0x4B : ESP replies with 10-byte key frame
 *   FPGA -> ESP  0x4E : ESP replies with 10-byte noise frame
 *   FPGA -> ESP  0x06 : ACK — delivery confirmed
 *   FPGA -> ESP  0x15 : NAK — retry requested
 *   Anything else    : ignore
 *
 * Frame format (10 bytes, raw binary, no CRLF, no ASCII):
 *   [TAG][P0 P1 P2 P3 P4 P5 P6 P7][CHK]
 *   TAG = 0x4B (key) or 0x4E (noise)
 *   P0..P7 = 64-bit value, MOST significant byte first
 *   CHK = (TAG ^ P0 ^ ... ^ P7) ^ 0xA5
 *
 * Swap rule (Requirement 4):
 *   When a rotation occurs, the new pair is staged as pending via link_stage_pending().
 *   The pending pair becomes active ONLY when a 0x4B arrives.
 *   0x4E always answers with the noise belonging to the last key frame sent.
 *   This guarantees the FPGA never receives a half-old/half-new pair.
 */

#ifndef FPGA_PROTOCOL_H
#define FPGA_PROTOCOL_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

/* TX callback type. Transmits exactly n bytes to FPGA UART (blocking/synchronous). */
typedef void (*fpga_tx_fn)(const uint8_t *data, size_t n);

/* Link state — holds active frames, staged pending frames, and delivery counters. */
typedef struct {
    uint8_t    key_frame[10];   /* active 10-byte key   frame */
    uint8_t    noise_frame[10]; /* active 10-byte noise frame */
    fpga_tx_fn tx;              /* UART transmit callback        */

    /* Delivery counters */
    int        key_acked;       /* 1 if key   frame was ACKed   */
    int        noise_acked;     /* 1 if noise frame was ACKed   */
    int        naks;            /* total NAK count               */

    /* Track last frame sent */
    uint8_t    last_sent_tag;   /* 0x4B, 0x4E, or 0x00 if none */

    /* Provisioned flag */
    bool       provisioned;

    /* Staged pending pair for key rotation */
    uint8_t    pending_key_frame[10];
    uint8_t    pending_noise_frame[10];
    bool       has_pending;
} fpga_link_t;

/*
 * link_init() — initialise from enc_key and noise_seed (M2).
 * Pre-builds active frames and clears pending status.
 */
void link_init(fpga_link_t *L,
               uint64_t     enc_key,
               uint64_t     noise_seed,
               fpga_tx_fn   tx);

/*
 * link_init_frames() — initialise from pre-built raw frames (M1).
 */
void link_init_frames(fpga_link_t  *L,
                      const uint8_t key_frame[10],
                      const uint8_t noise_frame[10],
                      fpga_tx_fn    tx);

/*
 * link_init_unprov() — initialise in unprovisioned state.
 * FPGA requests are recognised but nothing is transmitted.
 */
void link_init_unprov(fpga_link_t *L, fpga_tx_fn tx);

/*
 * link_update() — directly update active frames (M1/manual).
 */
void link_update(fpga_link_t *L, uint64_t enc_key, uint64_t noise_seed);

/*
 * link_stage_pending() — stage a new rotated key/noise pair without disrupting
 * an ongoing handshake. The pending pair becomes active only when 0x4B arrives.
 */
void link_stage_pending(fpga_link_t *L, uint64_t enc_key, uint64_t noise_seed);

/*
 * link_on_byte() — process one byte received from the FPGA UART.
 * Returns 1 for recognised commands (0x4B, 0x4E, 0x06, 0x15), 0 for ignored.
 * Always answers 0x4B / 0x4E every time, including repeats and after handshakes.
 */
int link_on_byte(fpga_link_t *L, uint8_t b);

#endif /* FPGA_PROTOCOL_H */

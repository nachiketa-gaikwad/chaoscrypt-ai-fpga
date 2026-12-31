/*
 * chaotic_keystream.h
 *
 * Portable implementation of the Q32.32 logistic-map keystream generator.
 * Bit-exact equivalent of chaotic_keystream.h.txt (the authoritative reference)
 * and provision_reference.py, verified against all known test vectors.
 *
 * This version does NOT use __int128 and compiles on Xtensa ESP32 GCC (8.4.0),
 * which does not support __int128 on 32-bit Xtensa.
 *
 * Algorithm (one logistic-map step):
 *
 *   omx   = (1 - x)  as unsigned 128-bit  = CK_ONE_Q32 - x  (wraps mod 2^128)
 *   p1    = x * omx  mod 2^128
 *   s1    = arithmetic_right_shift_128(p1, 32)
 *   p2    = CK_R_Q32 * s1  mod 2^128
 *   x_new = bits[95:32] of p2  (i.e., (uint64_t)(p2 >> 32))
 *   byte  = x_new >> 56
 *
 * Key implementation note (reason __int128 is NOT a simple drop-in):
 *   Because x is a 64-bit value and CK_ONE_Q32 = 2^32, the 128-bit
 *   subtraction CK_ONE_Q32 - x produces a 128-bit result whose HIGH 64 bits
 *   are UINT64_MAX (= 0xFFFFFFFFFFFFFFFF) whenever x > CK_ONE_Q32.
 *   A naive 64-bit-only subtraction discards this high word and gives the
 *   wrong p1.  This file handles it explicitly via the omx_hi flag.
 *
 * Known test vectors (cross-checked against Python reference and FPGA sims):
 *   keystream(0x0123456789ABCDEF, 8) == F7 8E 56 67 B1 15 F7 2E
 *   encrypt(DEADBEEFCAFEF00D, noise 0123456789ABCDEF) == 2923E8887BEB0723
 *   encrypt(123456789ABCDEF0, noise 0123456789ABCDEF) == E5BA001F2BA929DE
 *   state after 57050 steps from 0x123456789ABCDEF0 == 0xEE95828E30D93CA6
 *
 * Do NOT change: arithmetic, constants, integer widths, shift amounts, or
 * the omx_hi logic.  These are the exact semantics of the original __int128
 * version, translated to 64-bit arithmetic.
 */

#ifndef CHAOTIC_KEYSTREAM_H
#define CHAOTIC_KEYSTREAM_H

#include <stdint.h>
#include <stddef.h>

#define CK_ONE_Q32 0x0000000100000000ULL
#define CK_R_Q32   0x00000003FD70A3D7ULL   /* round(3.99 * 2^32) */

#define CK_TAG_KEY   0x4B
#define CK_TAG_NOISE 0x4E

/* -------------------------------------------------------------------------
 * Internal: 64×64 → 128-bit unsigned multiply.
 * Schoolbook method using four 32-bit partial products.
 * ------------------------------------------------------------------------- */
static inline void ck__mul64(uint64_t a, uint64_t b,
                              uint64_t *hi, uint64_t *lo)
{
    uint64_t a0 = (uint32_t)a,  a1 = a >> 32;
    uint64_t b0 = (uint32_t)b,  b1 = b >> 32;

    uint64_t ll = a0 * b0;
    uint64_t lh = a0 * b1;
    uint64_t hl = a1 * b0;
    uint64_t hh = a1 * b1;

    uint64_t mid      = lh + hl;
    uint64_t c_mid    = (mid < lh) ? (1ULL << 32) : 0ULL;  /* overflow carry */

    *lo = ll + (mid << 32);
    uint64_t c_lo     = (*lo < ll) ? 1ULL : 0ULL;

    *hi = hh + (mid >> 32) + c_mid + c_lo;
}

/* -------------------------------------------------------------------------
 * One logistic-map step.
 * Updates *state in-place, returns top byte of the new state (keystream byte).
 *
 * Equivalent to the original __int128 version:
 *   omx128 = (ck_u128)CK_ONE_Q32 - (ck_u128)(*state)  // wraps mod 2^128
 *   p1     = (*state) * omx128                          // mod 2^128
 *   s1     = (ck_i128)p1 >> 32                          // arithmetic shift
 *   p2     = (ck_u128)CK_R_Q32 * (ck_u128)s1           // mod 2^128
 *   ns     = (uint64_t)(p2 >> 32)                       // bits [95:32]
 *
 * Because x is at most 64 bits (high 64 bits of x128 = 0), and
 * CK_ONE_Q32 = 2^32, the 128-bit omx has:
 *   omx_lo = CK_ONE_Q32 - x  (uint64_t subtraction, wraps mod 2^64)
 *   omx_hi = UINT64_MAX      if x > CK_ONE_Q32  (borrow propagates)
 *            0               otherwise
 *
 * p1 = x * (omx_hi * 2^64 + omx_lo) mod 2^128
 *    = x*omx_hi*2^64 + x*omx_lo    (mod 2^128)
 *
 * x * omx_hi is either 0 or x * UINT64_MAX.
 * x * UINT64_MAX = x * (2^64 - 1) = x*2^64 - x.
 * Mod 2^64 (for the contribution to p1_hi): -x mod 2^64 = ~x + 1.
 * ------------------------------------------------------------------------- */
static inline uint8_t ck_step(uint64_t *state)
{
    uint64_t x = *state;

    /* --- compute omx (128-bit) --- */
    uint64_t omx_lo = CK_ONE_Q32 - x;   /* mod 2^64 */
    /* omx_hi is UINT64_MAX when x > ONE (borrow in 128-bit subtraction) */
    uint64_t omx_hi = (x > CK_ONE_Q32) ? UINT64_MAX : 0ULL;

    /* --- p1 = x * omx128  mod 2^128 --- */
    uint64_t p1_lo_hi, p1_lo;
    ck__mul64(x, omx_lo, &p1_lo_hi, &p1_lo);       /* 128b product of x * omx_lo */

    /* x * omx_hi  mod 2^64:
     *   omx_hi == 0        → 0
     *   omx_hi == UINT64_MAX → (2^64-1)*x mod 2^64 = -x mod 2^64 = (~x + 1) */
    uint64_t x_times_omx_hi = (omx_hi == 0ULL) ? 0ULL : (uint64_t)(-(int64_t)x);

    /* p1_hi = upper 64 bits of (x * omx_lo) + contribution from x * omx_hi */
    uint64_t p1_hi = p1_lo_hi + x_times_omx_hi;    /* mod 2^64 */

    /* --- s1 = arithmetic_right_shift_128(p1, 32) --- */
    uint64_t s1_lo = (p1_hi << 32) | (p1_lo >> 32);
    uint64_t s1_hi = (uint64_t)((int64_t)p1_hi >> 32);  /* arithmetic, sign-extends */

    /* --- p2 = CK_R_Q32 * s1  mod 2^128; need bits [95:32] --- */
    uint64_t rsl_hi, rsl_lo;
    ck__mul64(CK_R_Q32, s1_lo, &rsl_hi, &rsl_lo);
    /* R * s1_hi: only low 64 bits matter for p2_hi (mod 2^128 discards rest) */
    uint64_t rsh_contrib = CK_R_Q32 * s1_hi;        /* low 64 bits */

    uint64_t p2_hi = rsl_hi + rsh_contrib;           /* mod 2^64 */
    uint64_t p2_lo = rsl_lo;

    /* ns = bits [95:32] of p2 */
    uint64_t ns = (p2_hi << 32) | (p2_lo >> 32);
    *state = ns;
    return (uint8_t)(ns >> 56);
}

/* -------------------------------------------------------------------------
 * Generate len keystream bytes from seed into out[0..len-1].
 * ------------------------------------------------------------------------- */
static inline void ck_keystream(uint64_t seed, uint8_t *out, size_t len)
{
    uint64_t st = seed;
    for (size_t i = 0; i < len; i++) out[i] = ck_step(&st);
}

/* -------------------------------------------------------------------------
 * XOR an 8-byte model key with keystream(seed=noise).
 * key_in[0] = most significant byte (bits 63:56) — wire order.
 * XOR is its own inverse.
 * ------------------------------------------------------------------------- */
static inline void ck_xor_key(uint64_t noise,
                               const uint8_t key_in[8],
                               uint8_t key_out[8])
{
    uint8_t ks[8];
    ck_keystream(noise, ks, 8);
    for (int i = 0; i < 8; i++) key_out[i] = key_in[i] ^ ks[i];
}

/* -------------------------------------------------------------------------
 * Frame checksum: CHK = TAG ^ P0 ^ P1 ^ ... ^ P7 ^ 0xA5
 * ------------------------------------------------------------------------- */
static inline uint8_t ck_frame_checksum(uint8_t tag, const uint8_t p[8])
{
    uint8_t c = tag;
    for (int i = 0; i < 8; i++) c ^= p[i];
    return (uint8_t)(c ^ 0xA5);
}

/* -------------------------------------------------------------------------
 * Build 10-byte reply frame: [TAG][P0..P7][CHK]
 * ------------------------------------------------------------------------- */
static inline void ck_build_frame(uint8_t tag, const uint8_t p[8], uint8_t out[10])
{
    out[0] = tag;
    for (int i = 0; i < 8; i++) out[1 + i] = p[i];
    out[9] = ck_frame_checksum(tag, p);
}

/* -------------------------------------------------------------------------
 * 64-bit integer ↔ 8 bytes, MSB first (wire order).
 * ------------------------------------------------------------------------- */
static inline void ck_u64_to_bytes_msb(uint64_t v, uint8_t b[8])
{
    for (int i = 0; i < 8; i++) b[i] = (uint8_t)(v >> (56 - 8 * i));
}

static inline uint64_t ck_bytes_msb_to_u64(const uint8_t b[8])
{
    uint64_t v = 0;
    for (int i = 0; i < 8; i++) v = (v << 8) | b[i];
    return v;
}

#endif /* CHAOTIC_KEYSTREAM_H */

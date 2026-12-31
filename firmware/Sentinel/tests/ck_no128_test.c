/*
 * ck_no128_test.c
 *
 * Verifies the manual 128-bit implementation of ck_step against the known
 * test vectors from the Python reference and the original __int128 version.
 * Compiled on PC (x86-64) where __int128 IS available, so we can cross-check.
 *
 *   gcc -O2 -o ck_no128_test ck_no128_test.c && ./ck_no128_test
 */

#include <stdio.h>
#include <stdint.h>
#include <string.h>

/* ---- Original __int128 version ----------------------------------------- */
typedef unsigned __int128 ck_u128;
typedef __int128          ck_i128;
#define CK_ONE_Q32 0x0000000100000000ULL
#define CK_R_Q32   0x00000003FD70A3D7ULL

static uint8_t ck_step_128(uint64_t *state)
{
    ck_u128 x   = (ck_u128)(*state);
    ck_u128 omx = (ck_u128)CK_ONE_Q32 - x;
    ck_u128 p1  = x * omx;
    ck_i128 s1  = ((ck_i128)p1) >> 32;
    ck_u128 p2  = (ck_u128)CK_R_Q32 * (ck_u128)s1;
    uint64_t ns = (uint64_t)(p2 >> 32);
    *state = ns;
    return (uint8_t)(ns >> 56);
}

/* ---- Manual 64-bit version --------------------------------------------- */
static void mul64(uint64_t a, uint64_t b, uint64_t *hi, uint64_t *lo)
{
    uint64_t a0 = (uint32_t)a, a1 = a >> 32;
    uint64_t b0 = (uint32_t)b, b1 = b >> 32;

    uint64_t ll = a0 * b0;
    uint64_t lh = a0 * b1;
    uint64_t hl = a1 * b0;
    uint64_t hh = a1 * b1;

    uint64_t mid        = lh + hl;
    uint64_t carry_mid  = (mid < lh) ? (1ULL << 32) : 0ULL;

    *lo = ll + (mid << 32);
    uint64_t carry_lo   = (*lo < ll) ? 1ULL : 0ULL;

    *hi = hh + (mid >> 32) + carry_mid + carry_lo;
}

static uint8_t ck_step_64(uint64_t *state)
{
    uint64_t x   = *state;
    uint64_t omx = CK_ONE_Q32 - x;          /* wraps mod 2^64 */

    /* p1 (128-bit unsigned) = x * omx */
    uint64_t p1_hi, p1_lo;
    mul64(x, omx, &p1_hi, &p1_lo);

    /* s1 (128-bit) = arithmetic right shift of (signed)p1 by 32 */
    uint64_t s1_lo = (p1_hi << 32) | (p1_lo >> 32);
    uint64_t s1_hi = (uint64_t)((int64_t)p1_hi >> 32);   /* sign-extend */

    /* p2 (128-bit, need bits [95:32]) = R * s1 */
    uint64_t rsl_hi, rsl_lo;
    mul64(CK_R_Q32, s1_lo, &rsl_hi, &rsl_lo);
    uint64_t rsh_contrib = CK_R_Q32 * s1_hi;   /* low 64b of R*s1_hi → into p2_hi */

    uint64_t p2_hi = rsl_hi + rsh_contrib;     /* mod 2^64 */
    uint64_t p2_lo = rsl_lo;

    /* ns = bits [95:32] of p2 */
    uint64_t ns = (p2_hi << 32) | (p2_lo >> 32);
    *state = ns;
    return (uint8_t)(ns >> 56);
}

/* ---- Tests ------------------------------------------------------------- */
static int fails = 0;
#define CHECK(cond, msg) do { \
    if (cond) printf("PASS: %s\n", msg); \
    else { printf("FAIL: %s\n", msg); fails++; } \
} while(0)

int main(void)
{
    /* 1. Keystream byte-by-byte match for first 8 bytes */
    uint64_t s128 = 0x0123456789ABCDEFULL;
    uint64_t s64  = 0x0123456789ABCDEFULL;
    uint8_t  ks128[8], ks64[8];
    int match = 1;
    for (int i = 0; i < 8; i++) {
        ks128[i] = ck_step_128(&s128);
        ks64[i]  = ck_step_64(&s64);
        if (ks128[i] != ks64[i]) match = 0;
    }
    CHECK(match, "8-byte keystream: 64-bit version matches __int128 version");

    const uint8_t ks_expect[8] = {0xF7,0x8E,0x56,0x67,0xB1,0x15,0xF7,0x2E};
    CHECK(memcmp(ks64, ks_expect, 8) == 0,
          "keystream(0x0123456789ABCDEF,8) == F7 8E 56 67 B1 15 F7 2E");

    /* 2. 57,050-step final state */
    uint64_t st128 = 0x123456789ABCDEF0ULL;
    uint64_t st64  = 0x123456789ABCDEF0ULL;
    for (int i = 0; i < 57050; i++) {
        ck_step_128(&st128);
        ck_step_64(&st64);
    }
    CHECK(st64 == st128, "57,050-step state: 64-bit matches __int128");
    CHECK(st64 == 0xEE95828E30D93CA6ULL,
          "57,050-step state == 0xEE95828E30D93CA6");

    /* 3. Encrypt placeholder key */
    /* 64-bit keystream function */
    uint64_t key_in  = 0x123456789ABCDEF0ULL;
    uint64_t noise   = 0x0123456789ABCDEFULL;
    uint64_t enc64_state = noise;
    uint64_t enc_out = 0;
    uint8_t key_bytes[8], enc_bytes[8];
    for (int i = 0; i < 8; i++) key_bytes[i] = (uint8_t)(key_in >> (56 - 8*i));
    uint64_t ks_state = noise;
    for (int i = 0; i < 8; i++) {
        enc_bytes[i] = key_bytes[i] ^ ck_step_64(&ks_state);
    }
    for (int i = 0; i < 8; i++) enc_out = (enc_out << 8) | enc_bytes[i];
    CHECK(enc_out == 0xE5BA001F2BA929DEULL,
          "encrypt(123456789ABCDEF0, noise 0123456789ABCDEF) == E5BA001F2BA929DE");

    printf(fails ? "\n%d FAIL(S)\n" : "\nALL TESTS PASSED\n", fails);
    return fails != 0;
}

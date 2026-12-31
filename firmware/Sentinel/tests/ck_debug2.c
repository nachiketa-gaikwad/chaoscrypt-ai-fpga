/* ck_debug2.c — correct 128-bit approach: x is 64-bit, omx is 128-bit */
#include <stdio.h>
#include <stdint.h>
#include <string.h>

typedef unsigned __int128 ck_u128;
typedef __int128          ck_i128;
#define CK_ONE_Q32 0x0000000100000000ULL
#define CK_R_Q32   0x00000003FD70A3D7ULL

/* 64 x 64 -> 128-bit product (hi, lo) */
static void mul64_128(uint64_t a, uint64_t b, uint64_t *hi, uint64_t *lo)
{
    uint64_t a0 = (uint32_t)a, a1 = a >> 32;
    uint64_t b0 = (uint32_t)b, b1 = b >> 32;

    uint64_t ll = a0 * b0;
    uint64_t lh = a0 * b1;
    uint64_t hl = a1 * b0;
    uint64_t hh = a1 * b1;

    uint64_t mid       = lh + hl;
    uint64_t carry_mid = (mid < lh) ? (1ULL << 32) : 0ULL;

    *lo = ll + (mid << 32);
    uint64_t carry_lo = (*lo < ll) ? 1ULL : 0ULL;

    *hi = hh + (mid >> 32) + carry_mid + carry_lo;
}

/*
 * The correct decomposition:
 *
 *   x      is 64-bit (x_hi = 0, x_lo = x)
 *   omx128 is 128-bit = (omx_hi, omx_lo)
 *          where omx_lo = CK_ONE_Q32 - x  (uint64_t wrap)
 *          and   omx_hi = (x <= CK_ONE_Q32) ? 0 : UINT64_MAX
 *                       because (ck_u128)ONE - (ck_u128)x underflows for x>ONE,
 *                       giving 2^128 + ONE - x, whose high 64 bits are all 1s.
 *
 *   p1 = x * omx128 mod 2^128
 *      = x * omx_hi * 2^64  +  x * omx_lo
 *      mod 2^128
 *
 *   p1_lo  = (x * omx_lo) mod 2^64                = low 64b of mul64(x, omx_lo)
 *   p1_hi  = (x * omx_lo) / 2^64  +  (x * omx_hi) mod 2^64
 *           (the second term contributes to p1_hi only via its low 64 bits)
 *
 *   Since omx_hi is either 0 or UINT64_MAX:
 *     x * omx_hi = 0                     when omx_hi = 0
 *     x * omx_hi = -x mod 2^64 = ~x + 1  when omx_hi = UINT64_MAX
 *     (because UINT64_MAX * x = (2^64 - 1) * x = x*2^64 - x ≡ -x mod 2^64)
 */
static uint8_t ck_step_64(uint64_t *state)
{
    uint64_t x   = *state;
    uint64_t omx_lo = CK_ONE_Q32 - x;          /* low 64 bits of omx128 */
    /* high 64 bits of omx128: UINT64_MAX if x > ONE, else 0 */
    uint64_t omx_hi = (x > CK_ONE_Q32) ? UINT64_MAX : 0ULL;

    /* p1 = x * omx128 mod 2^128 */
    uint64_t p1_lo_hi, p1_lo_lo;
    mul64_128(x, omx_lo, &p1_lo_hi, &p1_lo_lo);   /* 128b product of low parts */

    /* x * omx_hi mod 2^64: since omx_hi is 0 or UINT64_MAX */
    uint64_t x_omx_hi;
    if (omx_hi == 0ULL) {
        x_omx_hi = 0ULL;
    } else {
        /* omx_hi == UINT64_MAX = -1 in two's complement */
        x_omx_hi = (uint64_t)(-(int64_t)x);       /* low 64 bits of x * UINT64_MAX = -x mod 2^64 */
    }

    /* p1_hi = (x * omx_lo)_hi  +  x_omx_hi  (mod 2^64, carry into 2^128 discarded) */
    uint64_t p1_hi = p1_lo_hi + x_omx_hi;
    uint64_t p1_lo = p1_lo_lo;

    /* s1 = arithmetic_right_shift_128(p1, 32) */
    uint64_t s1_lo = (p1_hi << 32) | (p1_lo >> 32);
    uint64_t s1_hi = (uint64_t)((int64_t)p1_hi >> 32);   /* arithmetic, sign-extend */

    /* p2 = CK_R_Q32 * s1  mod 2^128; we need bits [95:32] = (p2>>32) mod 2^64 */
    uint64_t rsl_hi, rsl_lo;
    mul64_128(CK_R_Q32, s1_lo, &rsl_hi, &rsl_lo);
    /* R * s1_hi contributes to p2_hi; only low 64 bits matter mod 2^128 */
    uint64_t rsh_contrib = CK_R_Q32 * s1_hi;

    uint64_t p2_hi = rsl_hi + rsh_contrib;   /* mod 2^64 */
    uint64_t p2_lo = rsl_lo;

    /* ns = bits[95:32] of p2 */
    uint64_t ns = (p2_hi << 32) | (p2_lo >> 32);
    *state = ns;
    return (uint8_t)(ns >> 56);
}

int main(void)
{
    /* Cross-check: step by step for seed 0x0123456789ABCDEF */
    uint64_t s128 = 0x0123456789ABCDEFULL;
    uint64_t s64  = 0x0123456789ABCDEFULL;
    uint8_t ks128[8], ks64[8];
    int match = 1;

    ck_u128 st128 = (ck_u128)s128;
    for (int i = 0; i < 8; i++) {
        ck_u128 x128   = st128;
        ck_u128 omx128 = (ck_u128)CK_ONE_Q32 - x128;
        ck_u128 p1_128 = x128 * omx128;
        ck_i128 s1_128 = ((ck_i128)p1_128) >> 32;
        ck_u128 p2_128 = (ck_u128)CK_R_Q32 * (ck_u128)s1_128;
        uint64_t ns128 = (uint64_t)(p2_128 >> 32);
        ks128[i] = (uint8_t)(ns128 >> 56);
        st128 = (ck_u128)ns128;

        ks64[i] = ck_step_64(&s64);
        if (ks128[i] != ks64[i]) match = 0;
    }

    int fails = 0;
#define CHECK(c, m) do { if(c){printf("PASS: %s\n",m);}else{printf("FAIL: %s\n",m);fails++;} } while(0)

    CHECK(match, "8-byte keystream matches __int128");
    const uint8_t expect[8] = {0xF7,0x8E,0x56,0x67,0xB1,0x15,0xF7,0x2E};
    CHECK(memcmp(ks64, expect, 8) == 0, "keystream == F7 8E 56 67 B1 15 F7 2E");

    /* 57,050-step test */
    uint64_t t128 = 0x123456789ABCDEF0ULL;
    uint64_t t64  = 0x123456789ABCDEF0ULL;
    ck_u128  ts128 = (ck_u128)t128;
    for (int i = 0; i < 57050; i++) {
        ck_u128 x128   = ts128;
        ck_u128 omx128 = (ck_u128)CK_ONE_Q32 - x128;
        ck_u128 p1_128 = x128 * omx128;
        ck_i128 s1_128 = ((ck_i128)p1_128) >> 32;
        ck_u128 p2_128 = (ck_u128)CK_R_Q32 * (ck_u128)s1_128;
        ts128 = (ck_u128)((uint64_t)(p2_128 >> 32));
        ck_step_64(&t64);
    }
    uint64_t final128 = (uint64_t)ts128;
    CHECK(t64 == final128, "57,050-step state matches __int128");
    CHECK(t64 == 0xEE95828E30D93CA6ULL, "57,050-step state == 0xEE95828E30D93CA6");

    printf(fails ? "\n%d FAIL(S)\n" : "\nALL TESTS PASSED\n", fails);
    return fails != 0;
}

/* Debug: print intermediate values for one step, compare implementations */
#include <stdio.h>
#include <stdint.h>

typedef unsigned __int128 ck_u128;
typedef __int128          ck_i128;
#define CK_ONE_Q32 0x0000000100000000ULL
#define CK_R_Q32   0x00000003FD70A3D7ULL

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

int main(void)
{
    uint64_t x = 0x0123456789ABCDEFULL;

    /* ---- __int128 path ---- */
    ck_u128 x128   = (ck_u128)x;
    ck_u128 omx128 = (ck_u128)CK_ONE_Q32 - x128;
    ck_u128 p1_128 = x128 * omx128;
    ck_i128 s1_128 = ((ck_i128)p1_128) >> 32;
    ck_u128 p2_128 = (ck_u128)CK_R_Q32 * (ck_u128)s1_128;
    uint64_t ns_128 = (uint64_t)(p2_128 >> 32);

    printf("=== __int128 ===\n");
    printf("x       = %016llX\n", (unsigned long long)x);
    printf("omx_lo  = %016llX\n", (unsigned long long)(uint64_t)omx128);
    printf("omx_hi  = %016llX\n", (unsigned long long)(uint64_t)(omx128 >> 64));
    printf("p1_lo   = %016llX\n", (unsigned long long)(uint64_t)p1_128);
    printf("p1_hi   = %016llX\n", (unsigned long long)(uint64_t)(p1_128 >> 64));
    printf("s1_lo   = %016llX\n", (unsigned long long)(uint64_t)s1_128);
    printf("s1_hi   = %016llX\n", (unsigned long long)(uint64_t)(s1_128 >> 64));
    printf("p2_lo   = %016llX\n", (unsigned long long)(uint64_t)p2_128);
    printf("p2_hi   = %016llX\n", (unsigned long long)(uint64_t)(p2_128 >> 64));
    printf("ns      = %016llX  byte=%02X\n\n", (unsigned long long)ns_128, (unsigned)(uint8_t)(ns_128 >> 56));

    /* ---- 64-bit path ---- */
    uint64_t omx = CK_ONE_Q32 - x;

    uint64_t p1_hi, p1_lo;
    mul64(x, omx, &p1_hi, &p1_lo);

    uint64_t s1_lo = (p1_hi << 32) | (p1_lo >> 32);
    uint64_t s1_hi = (uint64_t)((int64_t)p1_hi >> 32);

    uint64_t rsl_hi, rsl_lo;
    mul64(CK_R_Q32, s1_lo, &rsl_hi, &rsl_lo);
    uint64_t rsh_contrib = CK_R_Q32 * s1_hi;

    uint64_t p2_hi = rsl_hi + rsh_contrib;
    uint64_t p2_lo = rsl_lo;

    uint64_t ns = (p2_hi << 32) | (p2_lo >> 32);

    printf("=== 64-bit ===\n");
    printf("x       = %016llX\n", (unsigned long long)x);
    printf("omx     = %016llX\n", (unsigned long long)omx);
    printf("p1_hi   = %016llX\n", (unsigned long long)p1_hi);
    printf("p1_lo   = %016llX\n", (unsigned long long)p1_lo);
    printf("s1_hi   = %016llX\n", (unsigned long long)s1_hi);
    printf("s1_lo   = %016llX\n", (unsigned long long)s1_lo);
    printf("rsl_hi  = %016llX\n", (unsigned long long)rsl_hi);
    printf("rsl_lo  = %016llX\n", (unsigned long long)rsl_lo);
    printf("rsh_c   = %016llX\n", (unsigned long long)rsh_contrib);
    printf("p2_hi   = %016llX\n", (unsigned long long)p2_hi);
    printf("p2_lo   = %016llX\n", (unsigned long long)p2_lo);
    printf("ns      = %016llX  byte=%02X\n", (unsigned long long)ns, (unsigned)(uint8_t)(ns >> 56));

    return 0;
}

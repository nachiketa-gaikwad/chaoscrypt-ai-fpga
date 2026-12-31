/* Self-test for chaotic_keystream.h + fpga_responder.h. On a PC:
 *     gcc -O2 -o test_ck test_chaotic_keystream.c && ./test_ck
 * Every value was cross-checked against the FPGA RTL (Vivado/Icarus sims) and Aarya's manifest.
 */
#include <stdio.h>
#include <string.h>
#include "fpga_responder.h"

static int fails = 0;
#define CHECK(cond, msg) do { if (cond) printf("PASS: %s\n", msg); else { printf("FAIL: %s\n", msg); fails++; } } while (0)

static uint8_t sent[64]; static size_t sent_n;
static void mock_tx(const uint8_t *d, size_t n) { memcpy(sent, d, n); sent_n = n; }

int main(void)
{
    uint8_t ks[8], b[8], enc[8], expect[8], dec[8];

    ck_keystream(0x0123456789ABCDEFULL, ks, 8);
    const uint8_t ks_expect[8] = {0xF7,0x8E,0x56,0x67,0xB1,0x15,0xF7,0x2E};
    CHECK(memcmp(ks, ks_expect, 8) == 0, "keystream(seed=0x0123456789ABCDEF) == F78E5667B115F72E");

    ck_u64_to_bytes_msb(0xDEADBEEFCAFEF00DULL, b);
    ck_xor_key(0x0123456789ABCDEFULL, b, enc);
    ck_u64_to_bytes_msb(0x2923E8887BEB0723ULL, expect);
    CHECK(memcmp(enc, expect, 8) == 0, "encrypt(DEADBEEFCAFEF00D, noise 0123456789ABCDEF) == 2923E8887BEB0723");
    ck_xor_key(0x0123456789ABCDEFULL, enc, dec);
    CHECK(memcmp(dec, b, 8) == 0, "decrypt round-trip");

    uint64_t st = 0x123456789ABCDEF0ULL;
    for (int i = 0; i < 57050; i++) (void)ck_step(&st);
    CHECK(st == 0xEE95828E30D93CA6ULL, "57,050-step final state == 0xEE95828E30D93CA6 (Aarya's manifest)");

    /* placeholder model key + test noise -> the frames the FPGA must receive */
    ck_u64_to_bytes_msb(0x123456789ABCDEF0ULL, b);
    ck_xor_key(0x0123456789ABCDEFULL, b, enc);
    uint64_t enc64 = ck_bytes_msb_to_u64(enc);
    CHECK(enc64 == 0xE5BA001F2BA929DEULL, "encrypted key for placeholder key + test noise == E5BA001F2BA929DE");

    fpga_link_t L; link_init(&L, enc64, 0x0123456789ABCDEFULL, mock_tx);
    const uint8_t key_frame_exp[10]   = {0x4B,0xE5,0xBA,0x00,0x1F,0x2B,0xA9,0x29,0xDE,0xDB};
    const uint8_t noise_frame_exp[10] = {0x4E,0x01,0x23,0x45,0x67,0x89,0xAB,0xCD,0xEF,0xEB};
    CHECK(memcmp(L.key_frame, key_frame_exp, 10) == 0,   "key frame   == 4B E5 BA 00 1F 2B A9 29 DE DB");
    CHECK(memcmp(L.noise_frame, noise_frame_exp, 10) == 0, "noise frame == 4E 01 23 45 67 89 AB CD EF EB");

    /* responder behaviour */
    sent_n = 0; CHECK(link_on_byte(&L, 0x4B) == 1 && sent_n == 10 && memcmp(sent, key_frame_exp, 10) == 0, "0x4B -> key frame");
    CHECK(link_on_byte(&L, 0x06) == 1 && L.key_acked == 1, "ACK after key frame counted as key delivered");
    sent_n = 0; CHECK(link_on_byte(&L, 0x4E) == 1 && sent_n == 10 && memcmp(sent, noise_frame_exp, 10) == 0, "0x4E -> noise frame");
    CHECK(link_on_byte(&L, 0x06) == 1 && L.noise_acked == 1, "ACK after noise frame counted as noise delivered");
    CHECK(link_on_byte(&L, 0x15) == 1 && L.naks == 1, "NAK counted");
    sent_n = 0; CHECK(link_on_byte(&L, 0x00) == 0 && link_on_byte(&L, 0x77) == 0 && sent_n == 0, "unknown bytes ignored, nothing transmitted");

    printf(fails ? "\n%d TEST(S) FAILED\n" : "\nALL TESTS PASSED\n", fails);
    return fails != 0;
}

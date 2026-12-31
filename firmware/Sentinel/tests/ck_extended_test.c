/*
 * ck_extended_test.c
 *
 * Comprehensive PC-side verification for Project Sentinel key rotation:
 * 1. 20,000 random 64-bit seeds comparing portable ck_step (no __int128) vs
 *    the reference ck_step_128 (using __int128), checking state and byte output.
 * 2. All 4 authoritative test vectors from header/manifest.
 * 3. The new known-good pair (noise 0575664F4BC05E00 -> enc 2C27224F3C3D9970).
 * 4. Comprehensive swap rule tests:
 *    - Normal rotation lifecycle
 *    - Rotation staged between 0x4B and 0x4E (FPGA must receive matching pair)
 *    - Handshake re-requests and repeated 0x4B after completion
 *    - Unprovisioned behavior
 */

#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "fpga_responder.h"

/* Reference __int128 implementation */
typedef unsigned __int128 ck_u128;
typedef __int128          ck_i128;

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

static int fails = 0;
#define CHECK(cond, msg) do { \
    if (cond) { printf("PASS: %s\n", msg); } \
    else { printf("FAIL: %s\n", msg); fails++; } \
} while (0)

static uint8_t sent_buf[64];
static size_t  sent_len = 0;
static void mock_tx(const uint8_t *data, size_t n)
{
    memcpy(sent_buf, data, n);
    sent_len = n;
}

static uint64_t rand_u64(void)
{
    uint64_t v = 0;
    for (int i = 0; i < 4; i++) {
        v = (v << 16) | (rand() & 0xFFFF);
    }
    return v;
}

int main(void)
{
    printf("=================================================================\n");
    printf("Project Sentinel: Extended Keystream & Swap Rule Verification\n");
    printf("=================================================================\n\n");

    /* -----------------------------------------------------------------
     * Part 1: 20,000 Random Seeds Comparison (Portable vs __int128)
     * ----------------------------------------------------------------- */
    printf("--- Part 1: Portable vs __int128 Random Seed Comparison ---\n");
    srand(0x5E4710E1);
    const int NUM_SEEDS = 20000;
    const int STEPS_PER_SEED = 8;
    int mismatch_count = 0;

    for (int i = 0; i < NUM_SEEDS; i++) {
        uint64_t seed = rand_u64();
        uint64_t st_ref = seed;
        uint64_t st_port = seed;

        for (int step = 0; step < STEPS_PER_SEED; step++) {
            uint8_t byte_ref  = ck_step_128(&st_ref);
            uint8_t byte_port = ck_step(&st_port);

            if (st_ref != st_port || byte_ref != byte_port) {
                mismatch_count++;
                if (mismatch_count <= 5) {
                    printf("Mismatch on seed %016llX step %d: ref st=%016llX b=%02X vs port st=%016llX b=%02X\n",
                           (unsigned long long)seed, step,
                           (unsigned long long)st_ref, byte_ref,
                           (unsigned long long)st_port, byte_port);
                }
            }
        }
    }
    CHECK(mismatch_count == 0, "20,000 random seeds (160,000 steps): portable == __int128 reference bit-exact");

    /* -----------------------------------------------------------------
     * Part 2: Reference Vectors from Header / Manifest
     * ----------------------------------------------------------------- */
    printf("\n--- Part 2: Reference Test Vectors ---\n");
    uint8_t ks[8], b[8], enc[8], expect[8];

    /* Vector 1: Keystream generation */
    ck_keystream(0x0123456789ABCDEFULL, ks, 8);
    const uint8_t ks_expect[8] = {0xF7, 0x8E, 0x56, 0x67, 0xB1, 0x15, 0xF7, 0x2E};
    CHECK(memcmp(ks, ks_expect, 8) == 0, "Vector 1: keystream(0x0123456789ABCDEF, 8) == F78E5667B115F72E");

    /* Vector 2: DEADBEEFCAFEF00D encrypt */
    ck_u64_to_bytes_msb(0xDEADBEEFCAFEF00DULL, b);
    ck_xor_key(0x0123456789ABCDEFULL, b, enc);
    ck_u64_to_bytes_msb(0x2923E8887BEB0723ULL, expect);
    CHECK(memcmp(enc, expect, 8) == 0, "Vector 2: encrypt(DEADBEEFCAFEF00D, noise 0123456789ABCDEF) == 2923E8887BEB0723");

    /* Round-trip decrypt */
    uint8_t dec[8];
    ck_xor_key(0x0123456789ABCDEFULL, enc, dec);
    CHECK(memcmp(dec, b, 8) == 0, "Vector 2b: decrypt round-trip (model_key == enc XOR keystream(noise))");

    /* Vector 3: 57,050-step state check from manifest */
    uint64_t st = 0x123456789ABCDEF0ULL;
    for (int i = 0; i < 57050; i++) (void)ck_step(&st);
    CHECK(st == 0xEE95828E30D93CA6ULL, "Vector 3: 57,050-step state == 0xEE95828E30D93CA6");

    /* Vector 4: Placeholder model key + test noise */
    ck_u64_to_bytes_msb(0x123456789ABCDEF0ULL, b);
    ck_xor_key(0x0123456789ABCDEFULL, b, enc);
    uint64_t enc64 = ck_bytes_msb_to_u64(enc);
    CHECK(enc64 == 0xE5BA001F2BA929DEULL, "Vector 4: encrypt(123456789ABCDEF0, noise 0123456789ABCDEF) == E5BA001F2BA929DE");

    /* Vector 5: New known-good pair requested by Aarya */
    ck_xor_key(0x0575664F4BC05E00ULL, b, enc);
    uint64_t enc64_v5 = ck_bytes_msb_to_u64(enc);
    CHECK(enc64_v5 == 0x2C27224F3C3D9970ULL, "Vector 5: encrypt(123456789ABCDEF0, noise 0575664F4BC05E00) == 2C27224F3C3D9970");

    /* -----------------------------------------------------------------
     * Part 3: Swap Rule & Link Protocol Tests
     * ----------------------------------------------------------------- */
    printf("\n--- Part 3: Swap Rule & Protocol Verification ---\n");

    const uint64_t NOISE_1   = 0x0123456789ABCDEFULL;
    const uint64_t ENC_1     = 0xE5BA001F2BA929DEULL;

    const uint64_t NOISE_2   = 0x0575664F4BC05E00ULL;
    const uint64_t ENC_2     = 0x2C27224F3C3D9970ULL;

    /* Generate a third pair for rotation tests */
    const uint64_t NOISE_3   = 0xA1B2C3D4E5F60718ULL;
    uint8_t enc3_b[8];
    ck_xor_key(NOISE_3, b, enc3_b);
    const uint64_t ENC_3     = ck_bytes_msb_to_u64(enc3_b);

    fpga_link_t L;
    link_init(&L, ENC_1, NOISE_1, mock_tx);

    /* 3.1 Initial handshake with pair 1 */
    sent_len = 0;
    CHECK(link_on_byte(&L, 0x4B) == 1 && sent_len == 10 && L.key_frame[1] == 0xE5, "3.1: 0x4B sends key frame 1 (enc=E5BA...)");
    link_on_byte(&L, 0x06);
    CHECK(L.key_acked == 1, "3.1: 0x06 ACKs key frame 1");

    sent_len = 0;
    CHECK(link_on_byte(&L, 0x4E) == 1 && sent_len == 10 && L.noise_frame[1] == 0x01, "3.1: 0x4E sends noise frame 1 (noise=0123...)");
    link_on_byte(&L, 0x06);
    CHECK(L.noise_acked == 1, "3.1: 0x06 ACKs noise frame 1");

    /* 3.2 Stage rotation: pair 2 becomes pending */
    link_stage_pending(&L, ENC_2, NOISE_2);
    CHECK(L.has_pending == 1, "3.2: pair 2 staged as pending (has_pending == 1)");
    /* Before 0x4B arrives, active frames must still be pair 1 */
    CHECK(L.key_frame[1] == 0xE5 && L.noise_frame[1] == 0x01, "3.2: active frames remain pair 1 until 0x4B");

    /* 3.3 New handshake starts: 0x4B promotes pending pair 2 to active */
    sent_len = 0;
    CHECK(link_on_byte(&L, 0x4B) == 1 && sent_len == 10 && L.key_frame[1] == 0x2C, "3.3: 0x4B promotes pending pair 2 & sends key frame 2 (enc=2C27...)");
    CHECK(L.has_pending == 0, "3.3: has_pending cleared after 0x4B promotion");
    link_on_byte(&L, 0x06);

    /* 3.4 CRITICAL SWAP RULE TEST:
     * While waiting for 0x4E, rotation occurs and stages pair 3!
     * 0x4E MUST still send noise frame 2 (matching key frame 2), NOT noise frame 3! */
    link_stage_pending(&L, ENC_3, NOISE_3);
    CHECK(L.has_pending == 1, "3.4: pair 3 staged as pending during handshake");
    sent_len = 0;
    CHECK(link_on_byte(&L, 0x4E) == 1 && sent_len == 10 && sent_buf[1] == 0x05, "3.4: CRITICAL: 0x4E sends noise frame 2 (0575...), NOT pending noise 3!");
    link_on_byte(&L, 0x06);

    /* 3.5 Next handshake: 0x4B promotes pair 3 */
    sent_len = 0;
    CHECK(link_on_byte(&L, 0x4B) == 1 && sent_len == 10 && L.key_frame[1] == (uint8_t)(ENC_3 >> 56), "3.5: next 0x4B promotes pair 3 & sends key frame 3");
    sent_len = 0;
    CHECK(link_on_byte(&L, 0x4E) == 1 && sent_len == 10 && sent_buf[1] == 0xA1, "3.5: 0x4E sends noise frame 3 (A1B2...)");

    /* 3.6 Protocol resilience: answering after completed handshake */
    link_on_byte(&L, 0x06);
    CHECK(L.key_acked == 1 && L.noise_acked == 1, "3.6: handshake complete");
    sent_len = 0;
    CHECK(link_on_byte(&L, 0x4B) == 1 && sent_len == 10, "3.6: 0x4B arriving after completed handshake IS ALWAYS ANSWERED");

    /* 3.7 Retry after NAK */
    link_on_byte(&L, 0x15);
    CHECK(L.naks == 1, "3.7: NAK incremented counter");
    sent_len = 0;
    CHECK(link_on_byte(&L, 0x4B) == 1 && sent_len == 10, "3.7: 0x4B re-requested after NAK is answered");

    /* 3.8 Unprovisioned behavior */
    link_init_unprov(&L, mock_tx);
    sent_len = 0;
    CHECK(link_on_byte(&L, 0x4B) == 1 && sent_len == 0, "3.8: unprovisioned 0x4B recognized, nothing transmitted");
    sent_len = 0;
    CHECK(link_on_byte(&L, 0x4E) == 1 && sent_len == 0, "3.8: unprovisioned 0x4E recognized, nothing transmitted");

    printf("\n=================================================================\n");
    if (fails == 0) {
        printf("ALL EXTENDED TESTS & SWAP RULE TESTS PASSED!\n");
    } else {
        printf("TOTAL FAILURES: %d\n", fails);
    }
    printf("=================================================================\n");
    return fails != 0;
}

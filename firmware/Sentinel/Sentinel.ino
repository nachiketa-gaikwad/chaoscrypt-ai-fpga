/*
 * Sentinel.ino  -  Project Sentinel ESP32 firmware
 *
 * Automatic Key Rotation (60 s) with Atomic Swap Rule
 *
 * SENTINEL_MODE 1 : M1, hardcoded frames
 * SENTINEL_MODE 2 : M2, real noise + NVS storage + 60 s automatic rotation
 *
 * USB commands (M2, 115200 baud, line ending = New Line):
 *   KEY <16 hex digits>  wrap model key with FRESH noise and start rotation
 *   CLEAR                erase stored pair, wipe RAM model key, stop rotation
 *   STATUS               show current noise seed and encrypted key (only place keys appear)
 *
 * GPIO16 = FPGA UART RX, GPIO17 = FPGA UART TX, GPIO27 = noise comparator
 */

#include <Arduino.h>
#include "communication/fpga_protocol.h"
#include "provisioning/flash_store.h"

#include "provisioning/provisioner.h"
#include "entropy/entropy_source.h"
#include "crypto/chaotic_keystream.h"

#define SENTINEL_MODE    2     // 1 = M1 hardcoded, 2 = M2 provisioned + rotation
#define ROTATE_PERIOD_S  60    // Key rotation interval in seconds (e.g. 60 or 120)
#define DEBUG_ROTATION   0     // 1 = print silent [ROT] #n on rotation, 0 = completely silent

#if SENTINEL_MODE == 1
static const uint8_t M1_KEY_FRAME[10]   = { 0x4B, 0xE5, 0xBA, 0x00, 0x1F,
                                             0x2B, 0xA9, 0x29, 0xDE, 0xDB };
static const uint8_t M1_NOISE_FRAME[10] = { 0x4E, 0x01, 0x23, 0x45, 0x67,
                                             0x89, 0xAB, 0xCD, 0xEF, 0xEB };
#endif

static fpga_link_t g_link;

/* Model key held in RAM only — never written to flash, never printed */
static uint64_t g_model_key_ram   = 0;
static bool     g_model_key_valid = false;

/* Timing trackers for rotation and non-blocking UART coordination */
static uint32_t g_last_rotate_ms    = 0;
static uint32_t g_last_fpga_byte_ms = 0;
static uint32_t g_rot_count         = 0;

static void uart_tx_cb(const uint8_t *data, size_t n)
{
    Serial2.write(data, n);
    Serial2.flush();
}

#if SENTINEL_MODE == 2
static bool is_hex16(const String &s)
{
    if (s.length() != 16) return false;
    for (int i = 0; i < 16; i++) {
        if (!isxdigit((unsigned char)s[i])) return false;
    }
    return true;
}

static void print_status()
{
    uint64_t seed = 0, enckey = 0;
    if (flash_load(&seed, &enckey)) {
        Serial.println("STATUS: provisioned / rotation running");
        Serial.printf("  noise seed : %016llX\r\n", (unsigned long long)seed);
        Serial.printf("  enc key    : %016llX\r\n", (unsigned long long)enckey);
    } else {
        Serial.println("STATUS: NOT provisioned");
    }
}
#endif

void setup()
{
    Serial.begin(115200);
    delay(1500);   // let the serial monitor attach

    Serial.println();
    Serial.println("=== Sentinel ESP32 ===");

    /* Boot self-test: seed 0123456789ABCDEF must produce keystream F78E5667B115F72E */
    uint8_t self_test_ks[8];
    ck_keystream(0x0123456789ABCDEFULL, self_test_ks, 8);
    const uint8_t ref_ks[8] = {0xF7, 0x8E, 0x56, 0x67, 0xB1, 0x15, 0xF7, 0x2E};
    if (memcmp(self_test_ks, ref_ks, 8) != 0) {
        Serial.println("FATAL: keystream self-test FAILED. Refusing to run.");
        while (1) {
            delay(1000);
        }
    }

#if SENTINEL_MODE == 1
    Serial.println("Mode: M1 (hardcoded frames)");
#else
    Serial.println("Mode: M2 (provisioned + rotation)");
    Serial.println("Commands: KEY <16 hex> | CLEAR | STATUS");
#endif

    // Keep RX idle-high even if the FPGA wire is not connected yet
    pinMode(16, INPUT_PULLUP);
    Serial2.begin(9600, SERIAL_8N1, 16, 17);
    Serial.println("FPGA UART: Serial2 @ 9600 8N1  RX=GPIO16  TX=GPIO17");

#if SENTINEL_MODE == 1
    link_init_frames(&g_link, M1_KEY_FRAME, M1_NOISE_FRAME, uart_tx_cb);
    Serial.println("M1 frames loaded. Waiting for FPGA...");
#else
    entropy_source_init();   // GPIO27 as input

    uint64_t seed = 0, enckey = 0;
    if (flash_load(&seed, &enckey)) {
        /* Recover model key in RAM: model_key = enckey XOR keystream(seed) */
        uint8_t enc_bytes[8], model_bytes[8];
        ck_u64_to_bytes_msb(enckey, enc_bytes);
        ck_xor_key(seed, enc_bytes, model_bytes);
        g_model_key_ram   = ck_bytes_msb_to_u64(model_bytes);
        g_model_key_valid = true;

        link_init(&g_link, enckey, seed, uart_tx_cb);
        g_last_rotate_ms = millis();
        Serial.println("provisioned / rotation running");
    } else {
        Serial.println("NVS: no valid provisioning record.");
        Serial.println("  -> send 'KEY 123456789ABCDEF0' to provision.");
        link_init_unprov(&g_link, uart_tx_cb);
    }
#endif
}

void loop()
{
    // 1. Service FPGA UART requests (highest priority, non-blocking)
    while (Serial2.available() > 0) {
        uint8_t b = (uint8_t)Serial2.read();
        g_last_fpga_byte_ms = millis();
        link_on_byte(&g_link, b);
    }

#if SENTINEL_MODE == 2
    // 2. Non-blocking key rotation timer
    if (g_model_key_valid && (millis() - g_last_rotate_ms >= (ROTATE_PERIOD_S * 1000UL))) {
        // Postpone rotation if any FPGA byte arrived within the last 500 ms
        if (millis() - g_last_fpga_byte_ms >= 500) {
            uint64_t new_seed = 0, new_enckey = 0;
            ProvisionResult r = provisioner_run_fresh(g_model_key_ram, &new_seed, &new_enckey);
            if (r == PROV_OK) {
                link_stage_pending(&g_link, new_enckey, new_seed);
                g_rot_count++;
#if DEBUG_ROTATION
                Serial.printf("[ROT] #%lu\r\n", (unsigned long)g_rot_count);
#endif
            } else {
                // TRNG or NVS failed: keep current pair, print one error line, retry next period
                Serial.println("[ROT] ERROR: rotation failed, keeping current key");
            }
            g_last_rotate_ms = millis();
        }
    }

    // 3. USB command processing
    if (Serial.available() > 0) {
        String line = Serial.readStringUntil('\n');
        line.trim();

        if (line.startsWith("KEY ") || line.startsWith("key ")) {
            String hex_str = line.substring(4);
            hex_str.trim();

            if (is_hex16(hex_str)) {
                uint64_t model_key = strtoull(hex_str.c_str(), nullptr, 16);
                uint64_t seed = 0, enckey = 0;
                ProvisionResult r = provisioner_run_fresh(model_key, &seed, &enckey);

                if (r == PROV_OK) {
                    g_model_key_ram   = model_key;
                    g_model_key_valid = true;
                    if (!g_link.provisioned) {
                        link_init(&g_link, enckey, seed, uart_tx_cb);
                    } else {
                        link_stage_pending(&g_link, enckey, seed);
                    }
                    g_last_rotate_ms = millis();
                    Serial.println("provisioned / rotation running");
                } else if (r == PROV_ERR_ENTROPY) {
                    Serial.println("ERROR: entropy acquisition failed (circuit not connected or stuck).");
                } else if (r == PROV_ERR_NVS) {
                    Serial.println("ERROR: NVS write failed.");
                } else {
                    Serial.println("ERROR: unknown provisioning error.");
                }
            } else {
                Serial.println("ERROR: KEY needs exactly 16 hex digits (0-9, A-F).");
            }

        } else if (line.equalsIgnoreCase("CLEAR")) {
            flash_clear();
            link_init_unprov(&g_link, uart_tx_cb);
            g_model_key_ram   = 0;
            g_model_key_valid = false;
            Serial.println("Provisioning cleared. Send KEY <16 hex> to take FRESH noise.");

        } else if (line.equalsIgnoreCase("STATUS")) {
            print_status();

        } else if (line.length() > 0) {
            Serial.printf("Unknown command: '%s'\r\n", line.c_str());
            Serial.println("Supported: KEY <16 hex digits>, CLEAR, STATUS");
        }
    }
#endif
}
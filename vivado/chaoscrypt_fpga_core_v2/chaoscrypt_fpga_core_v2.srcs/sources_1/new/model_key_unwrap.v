`timescale 1ns / 1ps

// model_key_unwrap  (handshake v2 - FPGA is master, ESP only answers)
//
// Boot-time FSM. The FPGA asks the ESP for (1) the encrypted model key and
// (2) the noise value it was encrypted with, confirms each delivery with an
// ACK, then recovers the real model key:  model_key = enc_key XOR keystream(seed = noise).
//
// Wire protocol (UART 9600 8N1, byte values fixed):
//   FPGA -> ESP : 0x4B  request encrypted key        0x4E  request noise
//                 0x06  ACK (last frame accepted)    0x15  NAK (last frame rejected)
//   ESP  -> FPGA: 10-byte reply frame, MSB-first payload:
//                 [TAG][P0 P1 P2 P3 P4 P5 P6 P7][CHK]
//                 TAG = the request byte being answered (0x4B or 0x4E)
//                 CHK = (TAG ^ P0 ^ ... ^ P7) ^ 0xA5
//
// Failure handling (retries forever, nothing silent):
//   * bad checksum or wrong TAG  -> send NAK, discard bytes for QUIET_BYTES, re-request
//   * no complete reply within REPLY_TIMEOUT_BYTES byte-times -> discard for QUIET_BYTES, re-request
//   * ESP never speaks first; stray bytes outside a reply window are ignored.
//
// Timeouts are counted in BYTE TIMES (BYTE_CLKS = clock cycles per UART byte,
// supplied by esp_link_top) so they scale with the baud rate, in simulation too.
//
// REKEY (added 23 Oct 2026) - periodic re-key after boot
//   * If REKEY_SEC != 0, the SAME handshake (4B, ACK, 4E, ACK) is repeated
//     REKEY_SEC seconds after each completed handshake.
//   * The key recovered by a re-key lands in the shadow register unwrap_key
//     and is compared with model_key:
//       same key                     -> rekey_heartbeat toggles
//       different key                -> lockout = 1
//       REKEY_TRIES failed attempts  -> lockout = 1  (one NAK or one timeout = one attempt)
//     lockout stays 1 until reset; the FSM then stops talking to the ESP.
//   * model_key and model_key_valid are written ONCE (boot) and never change
//     afterwards. top_module starts weight_stream_fsm on the rising edge of
//     model_key_valid and never re-seeds the main chaotic_gen, so a second
//     rising edge would decrypt garbage into every weight buffer.
//   * The boot handshake is unchanged and still retries forever;
//     model_key_valid rises on exactly the same clock edge as before.
//   * REKEY_SEC = 0 (default) disables re-keying: identical to the old module.

module model_key_unwrap #(
    parameter BYTE_CLKS           = 104160,       // 10 bit-times at 100 MHz / 9600 baud
    parameter REPLY_TIMEOUT_BYTES = 100,          // ~104 ms at 9600 baud
    parameter QUIET_BYTES         = 50,           // ~52 ms at 9600 baud
    parameter SEC_CLKS            = 100_000_000,  // REKEY: clock cycles per second (= CLK_FREQ)
    parameter REKEY_SEC           = 0,            // REKEY: seconds between re-keys, 0 = off (1..65535)
    parameter REKEY_TRIES         = 3             // REKEY: failed attempts allowed per re-key (1..15)
)(
    input  wire        clk,
    input  wire        rst_n,

    // Byte-level interface to the ESP-facing uart_rx / uart_tx
    input  wire [7:0]  esp_rx_data,
    input  wire        esp_rx_valid,
    output reg          esp_tx_start,
    output reg  [7:0]   esp_tx_data,
    input  wire         esp_tx_busy,

    // Recovered model key - feeds the main chaotic_gen's seed
    output reg  [63:0] model_key,
    output reg          model_key_valid,

    // REKEY status
    output reg          rekey_heartbeat,   // REKEY: toggles after every successful re-key
    output reg          lockout            // REKEY: 1 = re-key failed or key mismatch (until reset)
);

    localparam [7:0] REQ_KEY   = 8'h4B;
    localparam [7:0] REQ_NOISE = 8'h4E;
    localparam [7:0] ACK       = 8'h06;
    localparam [7:0] NAK       = 8'h15;
    localparam [7:0] CHK_CONST = 8'hA5;

    localparam integer REPLY_TIMEOUT_CLKS = BYTE_CLKS * REPLY_TIMEOUT_BYTES;
    localparam integer QUIET_CLKS         = BYTE_CLKS * QUIET_BYTES;

    localparam [3:0] S_CMD      = 4'd0;   // load the request byte for the current phase
    localparam [3:0] S_TX_ISSUE = 4'd1;   // wait until uart_tx is idle, pulse start
    localparam [3:0] S_TX_W1    = 4'd2;   // start pulse is being sampled by uart_tx
    localparam [3:0] S_TX_W2    = 4'd3;   // wait until the byte has fully gone out
    localparam [3:0] S_RX       = 4'd4;   // collect the 10-byte reply (with timeout)
    localparam [3:0] S_QUIET    = 4'd5;   // discard everything for a while, then retry
    localparam [3:0] S_GEN_SEED = 4'd6;   // reseed the private chaotic_gen with the noise
    localparam [3:0] S_GEN_REL  = 4'd7;
    localparam [3:0] S_GEN_KICK = 4'd8;
    localparam [3:0] S_GEN_WAIT = 4'd9;
    localparam [3:0] S_DONE     = 4'd10;  // REKEY: key valid; counts seconds to the next re-key
    localparam [3:0] S_CHECK    = 4'd11;  // REKEY: boot -> publish key, re-key -> compare
    localparam [3:0] S_LOCKED   = 4'd12;  // REKEY: lockout, stay here until reset

    reg [3:0]  st;
    reg        phase;          // 0 = fetching encrypted key, 1 = fetching noise
    reg [7:0]  tx_byte;
    reg [3:0]  tx_ret;         // state to enter once the byte in tx_byte is sent
    reg [3:0]  rx_cnt;         // 0..9 = position inside the reply frame
    reg [7:0]  rx_tag;
    reg [7:0]  chk_acc;
    reg [63:0] rx_payload;
    reg [31:0] timer;
    reg [63:0] enc_key_reg, noise_reg;
    reg [3:0]  byte_ctr;

    reg [63:0] unwrap_key;     // REKEY: shadow register - every recovered key lands here first
    reg [31:0] sec_prescale;   // REKEY: clock cycles inside the current second
    reg [15:0] sec_cnt;        // REKEY: seconds since the last completed handshake
    reg [3:0]  fail_cnt;       // REKEY: failed attempts in the current re-key

    // Private chaotic_gen, used only to unwrap the model key
    reg         gen_rst_n;
    reg  [63:0] gen_seed;
    reg         gen_en;
    wire [7:0]  gen_keystream;
    wire        gen_valid;

    chaotic_gen boot_gen (
        .clk           (clk),
        .rst_n         (gen_rst_n),
        .en            (gen_en),
        .seed          (gen_seed),
        .keystream_out (gen_keystream),
        .valid_out     (gen_valid)
    );

    wire [7:0] expected_tag = phase ? REQ_NOISE : REQ_KEY;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= S_CMD; phase <= 1'b0; tx_byte <= 8'd0; tx_ret <= S_RX;
            rx_cnt <= 4'd0; rx_tag <= 8'd0; chk_acc <= 8'd0; rx_payload <= 64'd0;
            timer <= 32'd0; enc_key_reg <= 64'd0; noise_reg <= 64'd0; byte_ctr <= 4'd0;
            esp_tx_start <= 1'b0; esp_tx_data <= 8'd0;
            gen_rst_n <= 1'b0; gen_seed <= 64'd0; gen_en <= 1'b0;
            model_key <= 64'd0; model_key_valid <= 1'b0;
            unwrap_key <= 64'd0; sec_prescale <= 32'd0; sec_cnt <= 16'd0;   // REKEY
            fail_cnt <= 4'd0; rekey_heartbeat <= 1'b0; lockout <= 1'b0;     // REKEY
        end else begin
            esp_tx_start <= 1'b0;   // single-cycle pulses
            gen_en       <= 1'b0;

            case (st)
                // ---------- send a request ----------
                S_CMD: begin
                    tx_byte <= expected_tag;      // request byte == tag of the answer
                    tx_ret  <= S_RX;
                    rx_cnt  <= 4'd0;
                    chk_acc <= 8'd0;
                    timer   <= 32'd0;
                    st      <= S_TX_ISSUE;
                end

                // ---------- generic "send tx_byte, then go to tx_ret" ----------
                S_TX_ISSUE: begin
                    if (!esp_tx_busy) begin
                        esp_tx_data  <= tx_byte;
                        esp_tx_start <= 1'b1;
                        st           <= S_TX_W1;
                    end
                end
                S_TX_W1: st <= S_TX_W2;                       // busy rises one cycle after start
                S_TX_W2: if (!esp_tx_busy) st <= tx_ret;      // byte fully transmitted

                // ---------- receive and verify the 10-byte reply ----------
                S_RX: begin
                    timer <= timer + 32'd1;
                    if (esp_rx_valid) begin
                        case (rx_cnt)
                            4'd0: begin
                                rx_tag  <= esp_rx_data;
                                chk_acc <= esp_rx_data;
                                rx_cnt  <= 4'd1;
                            end
                            4'd9: begin   // checksum byte: decide
                                if (((chk_acc ^ CHK_CONST) == esp_rx_data) && (rx_tag == expected_tag)) begin
                                    tx_byte <= ACK;
                                    if (!phase) begin
                                        enc_key_reg <= rx_payload;
                                        phase       <= 1'b1;
                                        tx_ret      <= S_CMD;        // ask for the noise next
                                    end else begin
                                        noise_reg   <= rx_payload;
                                        tx_ret      <= S_GEN_SEED;   // both delivered: unwrap
                                    end
                                end else begin
                                    tx_byte <= NAK;
                                    tx_ret  <= S_QUIET;
                                end
                                timer <= 32'd0;
                                st    <= S_TX_ISSUE;
                            end
                            default: begin   // 1..8 = payload bytes, MSB first
                                rx_payload <= {rx_payload[55:0], esp_rx_data};
                                chk_acc    <= chk_acc ^ esp_rx_data;
                                rx_cnt     <= rx_cnt + 4'd1;
                            end
                        endcase
                    end else if (timer >= REPLY_TIMEOUT_CLKS) begin
                        timer <= 32'd0;
                        st    <= S_QUIET;       // nothing (complete) arrived: silently retry
                    end
                end

                // ---------- discard stray/late bytes, then re-request ----------
                // REKEY: during a re-key (model_key_valid = 1) every pass through here
                // is one failed attempt; after REKEY_TRIES of them -> lockout.
                // During boot (model_key_valid = 0) it retries forever, as before.
                S_QUIET: begin
                    timer <= timer + 32'd1;
                    if (timer >= QUIET_CLKS) begin
                        timer <= 32'd0;
                        if (model_key_valid && (fail_cnt >= REKEY_TRIES - 1)) begin   // REKEY
                            lockout <= 1'b1;                                          // REKEY
                            st      <= S_LOCKED;                                      // REKEY
                        end else begin                                                // REKEY
                            if (model_key_valid) fail_cnt <= fail_cnt + 4'd1;         // REKEY
                            st <= S_CMD;
                        end                                                           // REKEY
                    end
                end

                // ---------- unwrap: key = enc_key XOR keystream(seed = noise) ----------
                S_GEN_SEED: begin
                    gen_seed  <= noise_reg;
                    gen_rst_n <= 1'b0;
                    byte_ctr  <= 4'd0;
                    st        <= S_GEN_REL;
                end
                S_GEN_REL: begin
                    gen_rst_n <= 1'b1;
                    st        <= S_GEN_KICK;
                end
                S_GEN_KICK: begin
                    gen_en <= 1'b1;
                    st     <= S_GEN_WAIT;
                end
                S_GEN_WAIT: begin
                    if (gen_valid) begin
                        case (byte_ctr)   // REKEY: target is now unwrap_key (was model_key)
                            4'd0: unwrap_key[63:56] <= enc_key_reg[63:56] ^ gen_keystream;
                            4'd1: unwrap_key[55:48] <= enc_key_reg[55:48] ^ gen_keystream;
                            4'd2: unwrap_key[47:40] <= enc_key_reg[47:40] ^ gen_keystream;
                            4'd3: unwrap_key[39:32] <= enc_key_reg[39:32] ^ gen_keystream;
                            4'd4: unwrap_key[31:24] <= enc_key_reg[31:24] ^ gen_keystream;
                            4'd5: unwrap_key[23:16] <= enc_key_reg[23:16] ^ gen_keystream;
                            4'd6: unwrap_key[15:8]  <= enc_key_reg[15:8]  ^ gen_keystream;
                            4'd7: unwrap_key[7:0]   <= enc_key_reg[7:0]   ^ gen_keystream;
                            default: ;
                        endcase
                        if (byte_ctr == 4'd7) st <= S_CHECK;   // REKEY: was S_DONE
                        else begin
                            byte_ctr <= byte_ctr + 4'd1;
                            st       <= S_GEN_KICK;
                        end
                    end
                end

                // ---------- REKEY: decide what to do with the recovered key ----------
                S_CHECK: begin
                    sec_prescale <= 32'd0;                     // restart the re-key timer
                    sec_cnt      <= 16'd0;
                    if (!model_key_valid) begin                // boot: publish the key
                        model_key       <= unwrap_key;         // (same edge the old S_DONE set valid)
                        model_key_valid <= 1'b1;
                        st              <= S_DONE;
                    end else if (unwrap_key == model_key) begin   // re-key: same key -> OK
                        rekey_heartbeat <= ~rekey_heartbeat;
                        st              <= S_DONE;
                    end else begin                                // re-key: different key
                        lockout <= 1'b1;
                        st      <= S_LOCKED;
                    end
                end

                // ---------- REKEY: key valid; count seconds, then re-key ----------
                // (old S_DONE only held model_key_valid high; it now stays high by itself)
                S_DONE: begin
                    if (REKEY_SEC != 0) begin
                        if (sec_prescale >= SEC_CLKS - 1) begin
                            sec_prescale <= 32'd0;
                            if (sec_cnt >= REKEY_SEC - 1) begin
                                sec_cnt  <= 16'd0;
                                phase    <= 1'b0;      // encrypted key first, as at boot
                                fail_cnt <= 4'd0;
                                st       <= S_CMD;
                            end else
                                sec_cnt <= sec_cnt + 16'd1;
                        end else
                            sec_prescale <= sec_prescale + 32'd1;
                    end
                end

                // ---------- REKEY: locked out until reset; ESP no longer contacted ----------
                S_LOCKED: lockout <= 1'b1;

                default: st <= S_CMD;
            endcase
        end
    end

endmodule
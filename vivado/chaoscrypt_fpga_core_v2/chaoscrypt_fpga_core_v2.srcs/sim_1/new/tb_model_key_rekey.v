`timescale 1ns / 1ps

// tb_model_key_rekey - checks the periodic re-key added to model_key_unwrap
//
// Plays the ESP at byte level (same style as tb_model_key_unwrap). Short
// "seconds" (SEC_CLKS = 1000 cycles) and REKEY_SEC = 5, so a re-key starts
// 5000 cycles after each completed handshake.
//
//   A  boot handshake, pair 1                     -> model_key = KEY
//   B  re-key 1: DIFFERENT pair, same key         -> heartbeat 0->1, no lockout,
//                                                    request ~5000 cycles after boot
//   C  re-key 2: one corrupted frame, then good   -> NAK, retry, heartbeat 1->0
//   D  re-key 3: pair that unwraps to key 0       -> lockout, then FPGA silent
//   E  reset, boot again, then ESP silent         -> exactly 3 requests, lockout, silent
//
// Checked all the time: model_key_valid never drops and model_key never
// changes while out of reset.
//
// Pairs:
//   pair 1 : noise 0123456789ABCDEF  enc E5BA001F2BA929DE  (M1 frames, key 123456789ABCDEF0)
//   pair 2 : noise 0575664F4BC05E00  enc 2C27224F3C3D9970  (first M2 run 22 Oct, same key)
//   wrong  : noise 0123456789ABCDEF  enc F78E5667B115F72E  (keystream only -> key 0000000000000000)

module tb_model_key_rekey;
    localparam BYTE_CLKS   = 40;
    localparam SEC_CLKS    = 1000;
    localparam REKEY_SEC   = 5;
    localparam REKEY_TRIES = 3;
    localparam integer PERIOD_CLKS = SEC_CLKS * REKEY_SEC;   // 5000

    localparam [63:0] KEY       = 64'h123456789ABCDEF0;
    localparam [63:0] NOISE1    = 64'h0123456789ABCDEF;
    localparam [63:0] ENC1      = 64'hE5BA001F2BA929DE;
    localparam [63:0] NOISE2    = 64'h0575664F4BC05E00;
    localparam [63:0] ENC2      = 64'h2C27224F3C3D9970;
    localparam [63:0] ENC_WRONG = 64'hF78E5667B115F72E;

    reg clk = 0;  always #5 clk = ~clk;
    reg rst_n;
    reg [7:0] esp_rx_data;  reg esp_rx_valid;
    wire esp_tx_start;  wire [7:0] esp_tx_data;  wire esp_tx_busy;
    wire [63:0] model_key;  wire model_key_valid;
    wire rekey_heartbeat, lockout;

    model_key_unwrap #(
        .BYTE_CLKS(BYTE_CLKS), .REPLY_TIMEOUT_BYTES(100), .QUIET_BYTES(50),
        .SEC_CLKS(SEC_CLKS), .REKEY_SEC(REKEY_SEC), .REKEY_TRIES(REKEY_TRIES)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .esp_rx_data(esp_rx_data), .esp_rx_valid(esp_rx_valid),
        .esp_tx_start(esp_tx_start), .esp_tx_data(esp_tx_data), .esp_tx_busy(esp_tx_busy),
        .model_key(model_key), .model_key_valid(model_key_valid),
        .rekey_heartbeat(rekey_heartbeat), .lockout(lockout));

    // uart_tx-like busy: rises the cycle after start, lasts one byte time
    integer busy_cnt;
    assign esp_tx_busy = (busy_cnt != 0);
    always @(posedge clk) begin
        if (!rst_n) busy_cnt <= 0;
        else if (esp_tx_start) busy_cnt <= BYTE_CLKS;
        else if (busy_cnt != 0) busy_cnt <= busy_cnt - 1;
    end

    // log every byte the DUT transmits, with its time
    reg [7:0] tx_log [0:127];
    time      tx_t   [0:127];
    integer tx_n = 0, rd = 0, errors = 0;
    always @(posedge clk) if (esp_tx_start) begin
        tx_log[tx_n] <= esp_tx_data; tx_t[tx_n] <= $time; tx_n <= tx_n + 1;
    end

    // model_key_valid must never drop and model_key must never change (out of reset)
    reg        valid_prev = 1'b0;
    reg [63:0] key_prev   = 64'd0;
    time       t_valid    = 0;
    always @(posedge clk) begin
        if (rst_n && valid_prev && !model_key_valid) begin
            $display("FAIL: model_key_valid dropped at %0t", $time); errors = errors + 1;
        end
        if (rst_n && valid_prev && model_key_valid && (model_key !== key_prev)) begin
            $display("FAIL: model_key changed at %0t (%h -> %h)", $time, key_prev, model_key);
            errors = errors + 1;
        end
        if (rst_n && model_key_valid && !valid_prev) t_valid = $time;
        valid_prev <= rst_n ? model_key_valid : 1'b0;
        key_prev   <= model_key;
    end

    task chk(input ok, input [8*64-1:0] msg);
        begin
            if (ok !== 1'b1) begin $display("FAIL: %0s", msg); errors = errors + 1; end
            else             $display("OK  : %0s", msg);
        end
    endtask

    task expect_tx(input [7:0] exp);
        begin
            wait (tx_n > rd);
            if (tx_log[rd] !== exp) begin
                $display("FAIL: DUT byte #%0d = 0x%02h, expected 0x%02h", rd, tx_log[rd], exp);
                errors = errors + 1;
            end else $display("OK  : DUT byte #%0d = 0x%02h", rd, exp);
            rd = rd + 1;
        end
    endtask

    task send_byte(input [7:0] b);   // one ESP byte, one byte-time apart
        begin
            repeat (BYTE_CLKS - 2) @(negedge clk);
            @(negedge clk); esp_rx_data = b; esp_rx_valid = 1;
            @(negedge clk); esp_rx_valid = 0;
        end
    endtask

    task send_frame(input [7:0] tag, input [63:0] p, input corrupt);
        reg [7:0] c; integer i;
        begin
            c = tag;
            for (i = 7; i >= 0; i = i - 1) c = c ^ p[i*8 +: 8];
            c = c ^ 8'hA5;
            if (corrupt) c = c ^ 8'h01;
            repeat (2 * BYTE_CLKS) @(negedge clk);   // ESP turnaround
            send_byte(tag);
            for (i = 7; i >= 0; i = i - 1) send_byte(p[i*8 +: 8]);
            send_byte(c);
        end
    endtask

    task good_handshake(input [63:0] enc, input [63:0] noise);
        begin
            expect_tx(8'h4B);  send_frame(8'h4B, enc, 0);
            expect_tx(8'h06);
            expect_tx(8'h4E);  send_frame(8'h4E, noise, 0);
            expect_tx(8'h06);
        end
    endtask

    integer n_before, i;
    time    gap;
    initial begin
        rst_n = 0; esp_rx_valid = 0; esp_rx_data = 0;
        repeat (5) @(negedge clk);  rst_n = 1;

        // ---- A: boot ----
        $display("--- A: boot handshake (pair 1)");
        good_handshake(ENC1, NOISE1);
        wait (model_key_valid);
        repeat (5) @(negedge clk);
        chk(model_key === KEY,        "boot: model_key = 123456789ABCDEF0");
        chk(lockout === 1'b0,         "boot: no lockout");
        chk(rekey_heartbeat === 1'b0, "boot: heartbeat still 0");

        // ---- B: re-key 1, different pair for the same key ----
        $display("--- B: re-key 1 with a different pair (pair 2)");
        good_handshake(ENC2, NOISE2);
        gap = (tx_t[4] - t_valid) / 10;          // byte #4 = first request of re-key 1
        $display("     re-key 1 requested %0d cycles after boot (expected about 5002)", gap);
        chk((gap >= PERIOD_CLKS) && (gap <= PERIOD_CLKS + 20), "re-key 1: period correct");
        repeat (1000) @(negedge clk);
        chk(rekey_heartbeat === 1'b1, "re-key 1: heartbeat toggled 0->1");
        chk(lockout === 1'b0,         "re-key 1: no lockout");
        chk(model_key === KEY,        "re-key 1: model_key unchanged");

        // ---- C: re-key 2, one corrupted frame, then good (pair 1) ----
        $display("--- C: re-key 2, one corrupted frame then good");
        expect_tx(8'h4B);  send_frame(8'h4B, ENC1, 1);    // bad checksum
        expect_tx(8'h15);                                 // NAK
        good_handshake(ENC1, NOISE1);                     // retry succeeds
        repeat (1000) @(negedge clk);
        chk(rekey_heartbeat === 1'b0, "re-key 2: heartbeat toggled 1->0 after a retry");
        chk(lockout === 1'b0,         "re-key 2: no lockout");

        // ---- D: re-key 3, pair that unwraps to a DIFFERENT key ----
        $display("--- D: re-key 3 with a wrong-key pair");
        good_handshake(ENC_WRONG, NOISE1);   // checksums valid -> FPGA ACKs both, then compares
        repeat (1000) @(negedge clk);
        chk(lockout === 1'b1,         "re-key 3: key mismatch -> lockout");
        chk(rekey_heartbeat === 1'b0, "re-key 3: heartbeat not toggled");
        chk((model_key === KEY) && (model_key_valid === 1'b1), "re-key 3: model_key and valid unchanged");
        n_before = tx_n;
        repeat (3 * PERIOD_CLKS) @(negedge clk);
        chk(tx_n == n_before,         "after mismatch lockout: FPGA stays silent");

        // ---- E: reset clears lockout; then an ESP that stops answering ----
        $display("--- E: reset, boot again, then ESP silent");
        @(negedge clk); rst_n = 0;
        repeat (5) @(negedge clk);
        chk((lockout === 1'b0) && (model_key_valid === 1'b0), "reset clears lockout and key_valid");
        rst_n = 1;
        good_handshake(ENC1, NOISE1);
        wait (model_key_valid);
        repeat (5) @(negedge clk);
        chk((model_key === KEY) && (lockout === 1'b0), "second boot OK");
        n_before = tx_n;
        for (i = 0; i < REKEY_TRIES; i = i + 1) expect_tx(8'h4B);   // never answered
        repeat (100 * BYTE_CLKS + 50 * BYTE_CLKS + 200) @(negedge clk);  // last timeout + quiet
        chk(lockout === 1'b1,                  "ESP silent for 3 attempts -> lockout");
        chk(tx_n == n_before + REKEY_TRIES,    "exactly 3 requests before lockout");
        n_before = tx_n;
        repeat (3 * PERIOD_CLKS) @(negedge clk);
        chk(tx_n == n_before,                  "after silent-ESP lockout: FPGA stays silent");
        chk(model_key_valid === 1'b1,          "model_key_valid still 1 during lockout");

        if (errors == 0) $display("PASS: periodic re-key verified (OK, retry, mismatch lockout, silent-ESP lockout)");
        else             $display("DONE with %0d failure(s)", errors);
        $finish;
    end
    initial begin #5_000_000; $display("FAIL: testbench timed out"); $finish; end
endmodule
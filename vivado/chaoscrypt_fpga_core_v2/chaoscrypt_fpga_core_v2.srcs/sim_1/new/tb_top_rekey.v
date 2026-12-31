`timescale 1ns / 1ps

// tb_top_rekey - FULL-SYSTEM check of the periodic re-key (top_module, real data)
//
// Same fast-simulation clock/baud as tb_top_module (CLK_FREQ 10 kHz, both UARTs
// 1000 baud) plus REKEY_SEC = 1, so a re-key starts 10,000 cycles (100 us)
// after every completed handshake - over 100 re-keys during one inference.
//
// The ESP is a responder that answers EVERY 0x4B / 0x4E like the real firmware,
// and switches between two valid key pairs at every 0x4B (the same "swap only
// at a key request" rule the rotating ESP firmware will use).
//
//   Phase 1  re-keys run during weight decryption and the whole CNN
//            -> digit 7, all 10 FC2 scores exact, >= 100 re-keys, no NAK,
//               no lockout, model_key / model_key_valid never disturbed
//   Phase 2  reset, boot, image accepted, then the ESP goes silent mid-inference
//            -> lockout, LED0 off (internal key_valid still 1), a second image
//               is ignored, the finished result is NOT sent, result/digit LEDs dark
//   Phase 3  reset with the ESP back -> normal boot, lockout cleared, re-key OK
//
// Runs ~35 ms of simulated time (about twice tb_top_module).

module tb_top_rekey;
    localparam TB_CLK_FREQ  = 10_000;
    localparam TB_PC_BAUD   = 1_000;
    localparam TB_ESP_BAUD  = 1_000;
    localparam TB_REKEY_SEC = 1;
    localparam CLK_PERIOD   = 10;
    localparam integer PC_CPB  = TB_CLK_FREQ / TB_PC_BAUD;
    localparam integer ESP_CPB = TB_CLK_FREQ / TB_ESP_BAUD;

    localparam [63:0] NOISE1 = 64'h0123456789ABCDEF;   // pair 1 (M1 frames)
    localparam [63:0] ENC1   = 64'hE5BA001F2BA929DE;
    localparam [63:0] NOISE2 = 64'h0575664F4BC05E00;   // pair 2 (first M2 run, 22 Oct)
    localparam [63:0] ENC2   = 64'h2C27224F3C3D9970;
    localparam integer EXPECTED_DIGIT = 7;

    // ======== PASTE HERE from tb_top_module.v: the one line that starts with ========
    // ======== localparam [6271:0] IMG = 6272'h   (Aarya's digit-7 image)       ========
   localparam [6271:0] IMG = 6272'h000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002A5C4F4B1E12000000000000000000000000000000000000000000006F7F7F7F7F786363636363636363551A0000000000000000000000002139243951717F707F7F7F7D727F7F4600000000000000000000000000000000000821072121211D0A767F35000000000000000000000000000000000000000000000000297E680900000000000000000000000000000000000000000000000B747F29000000000000000000000000000000000000000000000000407F771600000000000000000000000000000000000000000000001D7C7F1F000000000000000000000000000000000000000000000000427F5D02000000000000000000000000000000000000000000000004667C1D0000000000000000000000000000000000000000000000003F7F5B000000000000000000000000000000000000000000000000257D781C0000000000000000000000000000000000000000000000096E7F53000000000000000000000000000000000000000000000001657F6D110000000000000000000000000000000000000000000000137F7F2600000000000000000000000000000000000000000000000F707F39000000000000000000000000000000000000000000000000427F7F1A00000000000000000000000000000000000000000000001E797F7F1A00000000000000000000000000000000000000000000003C7F7F6D1400000000000000000000000000000000000000000000003C7F6709000000000000000000000000000000000000000000000000000000000000000000000000000000000000;

    // ======== END OF PASTE ========

    // Aarya's expected FC2 scores for that image (same as tb_top_module)
    localparam signed [31:0] EXP0 = -2141;
    localparam signed [31:0] EXP1 = -2167;
    localparam signed [31:0] EXP2 = -1386;
    localparam signed [31:0] EXP3 = 319;
    localparam signed [31:0] EXP4 = -15739;
    localparam signed [31:0] EXP5 = -315;
    localparam signed [31:0] EXP6 = -21208;
    localparam signed [31:0] EXP7 = 21657;
    localparam signed [31:0] EXP8 = -3355;
    localparam signed [31:0] EXP9 = 4345;

    reg clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;

    reg  rst_n, pc_rx_line, esp_rx_line;
    wire pc_tx_line, esp_tx_line;
    wire dbg_model_key_valid, dbg_weights_loaded, dbg_image_ready;
    wire dbg_pool2_ready, dbg_fc1_result_ready, dbg_result_valid;
    wire [3:0] dbg_argmax_digit;
    wire dbg_rekey_heartbeat, dbg_lockout;

    top_module #(
        .CLK_FREQ(TB_CLK_FREQ), .PC_BAUD(TB_PC_BAUD), .ESP_BAUD(TB_ESP_BAUD),
        .REKEY_SEC(TB_REKEY_SEC)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .pc_rx(pc_rx_line), .pc_tx(pc_tx_line),
        .esp_rx(esp_rx_line), .esp_tx(esp_tx_line),
        .dbg_model_key_valid(dbg_model_key_valid), .dbg_weights_loaded(dbg_weights_loaded),
        .dbg_image_ready(dbg_image_ready), .dbg_pool2_ready(dbg_pool2_ready),
        .dbg_fc1_result_ready(dbg_fc1_result_ready), .dbg_result_valid(dbg_result_valid),
        .dbg_argmax_digit(dbg_argmax_digit),
        .dbg_rekey_heartbeat(dbg_rekey_heartbeat), .dbg_lockout(dbg_lockout)
    );

    integer errors = 0;

    task chk(input ok, input [8*64-1:0] msg);
        begin
            if (ok !== 1'b1) begin $display("FAIL: %0s", msg); errors = errors + 1; end
            else             $display("OK  : %0s", msg);
        end
    endtask

    task check_score(input integer idx, input signed [31:0] got, input signed [31:0] exp);
        begin
            if (got !== exp) begin
                $display("FAIL: FC2 score %0d = %0d, expected %0d", idx, got, exp);
                errors = errors + 1;
            end
        end
    endtask

    // ---------- ESP side: decode every FPGA byte (running from time 0) ----------
    reg [7:0] etx_log [0:4095];
    integer etx_n = 0, k;
    reg [7:0] mb;
    initial forever begin
        @(negedge esp_tx_line);
        repeat (ESP_CPB + ESP_CPB/2) @(posedge clk);
        for (k = 0; k < 8; k = k + 1) begin mb[k] = esp_tx_line; repeat (ESP_CPB) @(posedge clk); end
        etx_log[etx_n] = mb;
        etx_n = etx_n + 1;
    end

    task send_esp_serial(input [7:0] b);
        integer i;
        begin
            esp_rx_line = 0; repeat (ESP_CPB) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin esp_rx_line = b[i]; repeat (ESP_CPB) @(posedge clk); end
            esp_rx_line = 1; repeat (ESP_CPB) @(posedge clk);
        end
    endtask

    task send_esp_frame(input [7:0] tag, input [63:0] p);
        reg [7:0] c; integer i;
        begin
            c = tag;
            for (i = 7; i >= 0; i = i - 1) c = c ^ p[i*8 +: 8];
            c = c ^ 8'hA5;
            repeat (2 * 10 * ESP_CPB) @(posedge clk);          // ESP turnaround
            send_esp_serial(tag);
            for (i = 7; i >= 0; i = i - 1) send_esp_serial(p[i*8 +: 8]);   // MSB first
            send_esp_serial(c);
        end
    endtask

    // ---------- ESP responder: answers every request while esp_alive = 1 ----------
    reg        esp_alive = 1'b1;
    reg [63:0] cur_enc = 64'd0, cur_noise = 64'd0;
    integer    resp_rd = 0, key_req_n = 0, nak_n = 0;
    reg [7:0]  rb;
    initial forever begin
        wait (etx_n > resp_rd);
        rb = etx_log[resp_rd];
        resp_rd = resp_rd + 1;
        if (rb == 8'h15) nak_n = nak_n + 1;
        if (esp_alive && rb == 8'h4B) begin
            // switch pair only at a key request, so the noise always matches the key frame
            if (key_req_n % 2 == 0) begin cur_enc = ENC1; cur_noise = NOISE1; end
            else                    begin cur_enc = ENC2; cur_noise = NOISE2; end
            key_req_n = key_req_n + 1;
            send_esp_frame(8'h4B, cur_enc);
        end else if (esp_alive && rb == 8'h4E) begin
            send_esp_frame(8'h4E, cur_noise);
        end
    end

    // ---------- PC side ----------
    task send_pc_byte(input [7:0] b);
        integer i;
        begin
            pc_rx_line = 0; repeat (PC_CPB) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin pc_rx_line = b[i]; repeat (PC_CPB) @(posedge clk); end
            pc_rx_line = 1; repeat (PC_CPB) @(posedge clk);
        end
    endtask

    task send_image;
        integer n;
        begin
            send_pc_byte(8'hAA);
            for (n = 0; n < 784; n = n + 1) send_pc_byte(IMG[(783-n)*8 +: 8]);
        end
    endtask

    // every byte the FPGA sends to the PC
    integer pc_n = 0, j;
    reg [7:0] pc_byte, pc_last;
    initial forever begin
        @(negedge pc_tx_line);
        repeat (PC_CPB + PC_CPB/2) @(posedge clk);
        for (j = 0; j < 8; j = j + 1) begin pc_byte[j] = pc_tx_line; repeat (PC_CPB) @(posedge clk); end
        pc_last = pc_byte;
        pc_n = pc_n + 1;
    end

    // ---------- monitors ----------
    // internal model_key_valid never drops and model_key never changes while out of reset
    reg        kv_prev  = 1'b0;
    reg [63:0] key_prev = 64'd0;
    always @(posedge clk) begin
        if (rst_n && kv_prev && !dut.model_key_valid) begin
            $display("FAIL: internal model_key_valid dropped at %0t", $time); errors = errors + 1;
        end
        if (rst_n && kv_prev && dut.model_key_valid && (dut.model_key !== key_prev)) begin
            $display("FAIL: model_key changed at %0t", $time); errors = errors + 1;
        end
        kv_prev  <= rst_n ? dut.model_key_valid : 1'b0;
        key_prev <= dut.model_key;
    end

    // successful re-keys (heartbeat toggles) and image-buffer writes
    integer hb_n = 0, img_wr_n = 0;
    always @(dbg_rekey_heartbeat) if (rst_n === 1'b1) hb_n = hb_n + 1;
    always @(posedge clk) if (dut.img_write_en === 1'b1) img_wr_n = img_wr_n + 1;

    integer w, e0, hb_before, pc_before, wr_before;
    initial begin
        rst_n = 0; pc_rx_line = 1; esp_rx_line = 1;
        repeat (10) @(negedge clk);
        rst_n = 1;

        // ===================== Phase 1 =====================
        $display("=== Phase 1: full inference while re-keys run every %0d s (sim time)", TB_REKEY_SEC);
        wait (dbg_model_key_valid);
        $display("[%0t] model_key_valid", $time);
        wait (dbg_weights_loaded);
        $display("[%0t] weights_loaded (re-keys so far: %0d)", $time, hb_n);
        send_image;
        wait (dbg_image_ready);
        $display("[%0t] image_ready", $time);
        wait (pc_n > 0);
        repeat (20) @(posedge clk);
        $display("[%0t] result byte on pc_tx = %0d (expected %0d)", $time, pc_last, EXPECTED_DIGIT);
        chk(pc_last == EXPECTED_DIGIT,   "phase 1: result byte = 7");
        chk(pc_n == 1,                   "phase 1: exactly one result byte");
        chk(dbg_argmax_digit === 4'd7,   "phase 1: digit LEDs show 7");
        e0 = errors;
        check_score(0, dut.acc0, EXP0);  check_score(1, dut.acc1, EXP1);
        check_score(2, dut.acc2, EXP2);  check_score(3, dut.acc3, EXP3);
        check_score(4, dut.acc4, EXP4);  check_score(5, dut.acc5, EXP5);
        check_score(6, dut.acc6, EXP6);  check_score(7, dut.acc7, EXP7);
        check_score(8, dut.acc8, EXP8);  check_score(9, dut.acc9, EXP9);
        chk(errors == e0,                "phase 1: all 10 FC2 scores exact");
        $display("     re-keys completed during phase 1: %0d (key requests answered: %0d)", hb_n, key_req_n);
        chk(hb_n >= 100,                 "phase 1: at least 100 re-keys during the inference");
        chk(nak_n == 0,                  "phase 1: no NAK");
        chk(dbg_lockout === 1'b0,        "phase 1: no lockout");
        chk(dbg_model_key_valid === 1'b1,"phase 1: LED0 on");

        // ===================== Phase 2 =====================
        $display("=== Phase 2: reset, boot, image accepted, then the ESP goes silent");
        @(dbg_rekey_heartbeat);                  // a re-key just finished: ESP line idle
        repeat (100) @(negedge clk);
        rst_n = 0;  repeat (10) @(negedge clk);  rst_n = 1;
        wait (dbg_model_key_valid);
        wait (dbg_weights_loaded);
        $display("[%0t] second boot: key valid, weights loaded", $time);
        pc_before = pc_n;
        send_image;
        wait (dbg_image_ready);
        $display("[%0t] image_ready - CNN running, ESP goes silent now", $time);
        esp_alive = 0;
        w = 0;
        while ((dbg_lockout !== 1'b1) && (w < 200_000)) begin @(posedge clk); w = w + 1; end
        $display("[%0t] lockout after %0d cycles", $time, w);
        chk(dbg_lockout === 1'b1,          "phase 2: silent ESP -> lockout");
        chk(dut.result_seen === 1'b0,      "phase 2: lockout came before the CNN finished");
        chk(dbg_model_key_valid === 1'b0,  "phase 2: LED0 off during lockout");
        chk(dut.model_key_valid === 1'b1,  "phase 2: internal model_key_valid still 1");
        wr_before = img_wr_n;
        send_image;                        // second image while locked out
        repeat (1000) @(posedge clk);
        chk(img_wr_n == wr_before,         "phase 2: second image ignored (no image writes)");
        w = 0;
        while ((dut.result_seen !== 1'b1) && (w < 2_000_000)) begin @(posedge clk); w = w + 1; end
        repeat (2000) @(posedge clk);      // longer than one PC byte
        chk(dut.result_seen === 1'b1,      "phase 2: CNN still finished internally");
        chk(dut.argmax_idx == 4'd7,        "phase 2: internal result is 7 (but not sent)");
        chk(pc_n == pc_before,             "phase 2: result byte NOT sent during lockout");
        chk(dbg_result_valid === 1'b0,     "phase 2: result LED dark");
        chk(dbg_argmax_digit === 4'd0,     "phase 2: digit LEDs dark");

        // ===================== Phase 3 =====================
        $display("=== Phase 3: reset with the ESP back");
        esp_alive = 1;
        @(negedge clk); rst_n = 0;  repeat (10) @(negedge clk);  rst_n = 1;
        w = 0;
        while ((dbg_model_key_valid !== 1'b1) && (w < 100_000)) begin @(posedge clk); w = w + 1; end
        chk(dbg_model_key_valid === 1'b1,  "phase 3: boots again, LED0 on");
        chk(dbg_lockout === 1'b0,          "phase 3: lockout cleared by reset");
        hb_before = hb_n;
        w = 0;
        while ((hb_n == hb_before) && (w < 100_000)) begin @(posedge clk); w = w + 1; end
        chk(hb_n == hb_before + 1,         "phase 3: re-key succeeds again");

        if (errors == 0) $display("PASS: re-key runs during inference without disturbing it; lockout blocks image, result and LEDs; reset recovers");
        else             $display("DONE with %0d failure(s)", errors);
        $finish;
    end

    initial begin
        #200_000_000;
        $display("FAIL: testbench timed out");
        $finish;
    end
endmodule
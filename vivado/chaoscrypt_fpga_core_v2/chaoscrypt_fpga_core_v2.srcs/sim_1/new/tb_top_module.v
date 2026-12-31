`timescale 1ns / 1ps

// tb_top_module  -  FULL-SYSTEM check with REAL data (handshake v2)
//
//  * ESP side is played bit by bit: FPGA asks for the key (0x4B) and noise (0x4E),
//    this testbench answers with 10-byte frames and checks the FPGA's ACKs.
//    Key pair: placeholder model key 123456789ABCDEF0, noise 0123456789ABCDEF,
//    encrypted key E5BA001F2BA929DE  ->  the weights decrypt CORRECTLY.
//  * PC side sends Aarya's test image (MNIST test[0], digit 7), already quantized
//    to INT8 as (raw*127+127)//255, behind the 0xAA sync byte.
//  * PASS = the byte on pc_tx is 7 AND all 10 FC2 scores equal Aarya's
//    integer-model values exactly.
//
// Fast simulation only changes baud/clock ratios (top_module parameters); the
// hardware defaults are untouched. A run takes ~20 ms of simulated time.

module tb_top_module;
    localparam TB_CLK_FREQ = 10_000;
    localparam TB_PC_BAUD  = 1_000;
    localparam TB_ESP_BAUD = 1_000;
    localparam CLK_PERIOD  = 10;
    localparam integer PC_CPB  = TB_CLK_FREQ / TB_PC_BAUD;
    localparam integer ESP_CPB = TB_CLK_FREQ / TB_ESP_BAUD;

    localparam [63:0] NOISE = 64'h0123456789ABCDEF;
    localparam [63:0] ENC   = 64'hE5BA001F2BA929DE;
    localparam integer EXPECTED_DIGIT = 7;

    // Aarya's test image, byte 0 (top-left pixel) first = most significant byte
    localparam [6271:0] IMG = 6272'h000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002A5C4F4B1E12000000000000000000000000000000000000000000006F7F7F7F7F786363636363636363551A0000000000000000000000002139243951717F707F7F7F7D727F7F4600000000000000000000000000000000000821072121211D0A767F35000000000000000000000000000000000000000000000000297E680900000000000000000000000000000000000000000000000B747F29000000000000000000000000000000000000000000000000407F771600000000000000000000000000000000000000000000001D7C7F1F000000000000000000000000000000000000000000000000427F5D02000000000000000000000000000000000000000000000004667C1D0000000000000000000000000000000000000000000000003F7F5B000000000000000000000000000000000000000000000000257D781C0000000000000000000000000000000000000000000000096E7F53000000000000000000000000000000000000000000000001657F6D110000000000000000000000000000000000000000000000137F7F2600000000000000000000000000000000000000000000000F707F39000000000000000000000000000000000000000000000000427F7F1A00000000000000000000000000000000000000000000001E797F7F1A00000000000000000000000000000000000000000000003C7F7F6D1400000000000000000000000000000000000000000000003C7F6709000000000000000000000000000000000000000000000000000000000000000000000000000000000000;

    // Aarya's expected FC2 scores for that image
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

    top_module #(
        .CLK_FREQ(TB_CLK_FREQ), .PC_BAUD(TB_PC_BAUD), .ESP_BAUD(TB_ESP_BAUD)
    ) dut (
        .clk(clk), .rst_n(rst_n),
        .pc_rx(pc_rx_line), .pc_tx(pc_tx_line),
        .esp_rx(esp_rx_line), .esp_tx(esp_tx_line),
        .dbg_model_key_valid(dbg_model_key_valid), .dbg_weights_loaded(dbg_weights_loaded),
        .dbg_image_ready(dbg_image_ready), .dbg_pool2_ready(dbg_pool2_ready),
        .dbg_fc1_result_ready(dbg_fc1_result_ready), .dbg_result_valid(dbg_result_valid),
        .dbg_argmax_digit(dbg_argmax_digit)
    );

    integer errors = 0;

    // ---------- ESP side: serial monitor (running from time 0) + frame sender ----------
    reg [7:0] etx_log [0:63];
    integer etx_n = 0, rd = 0, k;
    reg [7:0] mb;
    initial forever begin
        @(negedge esp_tx_line);
        repeat (ESP_CPB + ESP_CPB/2) @(posedge clk);
        for (k = 0; k < 8; k = k + 1) begin mb[k] = esp_tx_line; repeat (ESP_CPB) @(posedge clk); end
        etx_log[etx_n] = mb;
        etx_n = etx_n + 1;
    end

    task expect_fpga_byte(input [7:0] exp);
        begin
            wait (etx_n > rd);
            if (etx_log[rd] !== exp) begin
                $display("FAIL: FPGA byte #%0d = 0x%02h, expected 0x%02h", rd, etx_log[rd], exp);
                errors = errors + 1;
            end else $display("[%0t] OK  : FPGA byte #%0d = 0x%02h", $time, rd, exp);
            rd = rd + 1;
        end
    endtask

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

    // ---------- PC side: image sender + result listener (running from time 0) ----------
    task send_pc_byte(input [7:0] b);
        integer i;
        begin
            pc_rx_line = 0; repeat (PC_CPB) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin pc_rx_line = b[i]; repeat (PC_CPB) @(posedge clk); end
            pc_rx_line = 1; repeat (PC_CPB) @(posedge clk);
        end
    endtask

    reg [7:0] got_byte;
    reg result_received = 0;
    integer j;
    initial begin
        @(negedge pc_tx_line);
        repeat (PC_CPB + PC_CPB/2) @(posedge clk);
        for (j = 0; j < 8; j = j + 1) begin got_byte[j] = pc_tx_line; repeat (PC_CPB) @(posedge clk); end
        result_received = 1;
    end

    task check_score(input integer idx, input signed [31:0] got, input signed [31:0] exp);
        begin
            if (got !== exp) begin
                $display("FAIL: FC2 score %0d = %0d, expected %0d", idx, got, exp);
                errors = errors + 1;
            end
        end
    endtask

    integer n;
    initial begin
        rst_n = 0; pc_rx_line = 1; esp_rx_line = 1;
        repeat (10) @(posedge clk);
        rst_n = 1;

        // ---- handshake v2: key, ACK, noise, ACK ----
        expect_fpga_byte(8'h4B);  send_esp_frame(8'h4B, ENC);
        expect_fpga_byte(8'h06);
        expect_fpga_byte(8'h4E);  send_esp_frame(8'h4E, NOISE);
        expect_fpga_byte(8'h06);

        wait (dbg_model_key_valid);
        $display("[%0t] model_key_valid - key unwrap succeeded", $time);
        wait (dbg_weights_loaded);
        $display("[%0t] weights_loaded - full weight stream decrypted", $time);

        // ---- PC sends Aarya's test image ----
        send_pc_byte(8'hAA);
        for (n = 0; n < 784; n = n + 1) send_pc_byte(IMG[(783-n)*8 +: 8]);
        wait (dbg_image_ready);
        $display("[%0t] image_ready", $time);

        // ---- wait for the real result ----
        wait (result_received);
        repeat (20) @(posedge clk);
        $display("[%0t] result byte on pc_tx = %0d (expected %0d)", $time, got_byte, EXPECTED_DIGIT);
        if (got_byte !== EXPECTED_DIGIT) begin
            $display("FAIL: predicted digit mismatch");
            errors = errors + 1;
        end
        check_score(0, dut.acc0, EXP0);  check_score(1, dut.acc1, EXP1);
        check_score(2, dut.acc2, EXP2);  check_score(3, dut.acc3, EXP3);
        check_score(4, dut.acc4, EXP4);  check_score(5, dut.acc5, EXP5);
        check_score(6, dut.acc6, EXP6);  check_score(7, dut.acc7, EXP7);
        check_score(8, dut.acc8, EXP8);  check_score(9, dut.acc9, EXP9);

        if (errors == 0)
            $display("PASS: full system matches Aarya's integer model - digit %0d and all 10 FC2 scores exact", got_byte);
        else
            $display("DONE with %0d failure(s)", errors);
        $finish;
    end

    initial begin
        #200_000_000;   // 200 ms safety timeout
        $display("FAIL: testbench timed out - something in the chain never completed");
        $finish;
    end
endmodule
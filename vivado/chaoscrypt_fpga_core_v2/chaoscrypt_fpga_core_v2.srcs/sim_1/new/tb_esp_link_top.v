`timescale 1ns / 1ps
// tb_esp_link_top - SERIAL-level check of the whole ESP link (real uart_rx, uart_tx,
// model_key_unwrap, chaotic_gen). The ESP is played bit by bit; one fault is injected
// (corrupted checksum on the first key reply). Expected DUT bytes: 4B 15 4B 06 4E 06.
module tb_esp_link_top;
    localparam CLK_FREQ = 10_000, BAUD = 1_000;
    localparam CPB = CLK_FREQ / BAUD;               // clocks per bit (10)
    localparam [63:0] KEY = 64'h123456789ABCDEF0, NOISE = 64'h0123456789ABCDEF, ENC = 64'hE5BA001F2BA929DE;

    reg clk = 0; always #5 clk = ~clk;
    reg rst_n, esp_rx_line;  wire esp_tx_line;
    wire [63:0] model_key;   wire model_key_valid;

    esp_link_top #(.CLK_FREQ(CLK_FREQ), .BAUD(BAUD)) dut (
        .clk(clk), .rst_n(rst_n), .esp_rx(esp_rx_line), .esp_tx(esp_tx_line),
        .model_key(model_key), .model_key_valid(model_key_valid));

    // serial monitor: decodes every byte the FPGA sends (started BEFORE reset is released)
    reg [7:0] etx_log [0:63]; integer etx_n = 0, rd = 0, errors = 0, k; reg [7:0] mb;
    initial forever begin
        @(negedge esp_tx_line);
        repeat (CPB + CPB/2) @(posedge clk);
        for (k = 0; k < 8; k = k + 1) begin mb[k] = esp_tx_line; repeat (CPB) @(posedge clk); end
        etx_log[etx_n] = mb; etx_n = etx_n + 1;
    end

    task expect_tx(input [7:0] exp);
        begin
            wait (etx_n > rd);
            if (etx_log[rd] !== exp) begin $display("FAIL: FPGA byte #%0d = 0x%02h, expected 0x%02h", rd, etx_log[rd], exp); errors = errors + 1; end
            else $display("OK  : FPGA byte #%0d = 0x%02h", rd, exp);
            rd = rd + 1;
        end
    endtask

    task send_serial(input [7:0] b);
        integer i;
        begin
            esp_rx_line = 0; repeat (CPB) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin esp_rx_line = b[i]; repeat (CPB) @(posedge clk); end
            esp_rx_line = 1; repeat (CPB) @(posedge clk);
        end
    endtask

    task send_frame(input [7:0] tag, input [63:0] p, input corrupt);
        reg [7:0] c; integer i;
        begin
            c = tag; for (i = 7; i >= 0; i = i - 1) c = c ^ p[i*8 +: 8];
            c = c ^ 8'hA5; if (corrupt) c = c ^ 8'h01;
            repeat (2 * 10 * CPB) @(posedge clk);          // ESP turnaround
            send_serial(tag);
            for (i = 7; i >= 0; i = i - 1) send_serial(p[i*8 +: 8]);   // back-to-back, MSB first
            send_serial(c);
        end
    endtask

    initial begin
        rst_n = 0; esp_rx_line = 1;
        repeat (10) @(posedge clk); rst_n = 1;
        expect_tx(8'h4B);  send_frame(8'h4B, ENC, 1);   // corrupted checksum
        expect_tx(8'h15);                                // NAK
        expect_tx(8'h4B);  send_frame(8'h4B, ENC, 0);   // retry, good
        expect_tx(8'h06);                                // ACK
        expect_tx(8'h4E);  send_frame(8'h4E, NOISE, 0);
        expect_tx(8'h06);
        wait (model_key_valid); repeat (5) @(posedge clk);
        if (model_key !== KEY) begin $display("FAIL: model_key=%h expected %h", model_key, KEY); errors = errors + 1; end
        else $display("OK  : model_key = %h", model_key);
        if (errors == 0) $display("PASS: ESP link verified at serial level (real UART modules)"); else $display("DONE with %0d failure(s)", errors);
        $finish;
    end
    initial begin #50_000_000; $display("FAIL: timed out"); $finish; end
endmodule
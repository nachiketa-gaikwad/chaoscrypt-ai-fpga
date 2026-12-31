`timescale 1ns / 1ps

// tb_model_key_unwrap  (handshake v2, byte-level, WITH FAULT INJECTION)
//
// Plays the ESP at byte level against model_key_unwrap and injects faults:
//   key request  #1 -> reply with a corrupted checksum         (expect NAK, retry)
//                       + a stray junk byte during the quiet window (must be ignored)
//   key request  #2 -> good reply                                (expect ACK)
//   noise req    #1 -> reply with the KEY frame (wrong TAG)      (expect NAK, retry)
//   noise req    #2 -> no reply at all                           (expect silent timeout, retry)
//   noise req    #3 -> good reply                                (expect ACK)
// Then checks the recovered model key. Uses the real placeholder key/noise pair.
//
// Expected bytes sent by the DUT: 4B 15 4B 06 4E 15 4E 4E 06

module tb_model_key_unwrap;
    localparam BYTE_CLKS = 40;                       // cycles per UART byte (sim)
    localparam [63:0] KEY   = 64'h123456789ABCDEF0;  // placeholder model key (current .coe)
    localparam [63:0] NOISE = 64'h0123456789ABCDEF;
    localparam [63:0] ENC   = 64'hE5BA001F2BA929DE;  // KEY ^ keystream(NOISE)

    reg clk = 0;  always #5 clk = ~clk;
    reg rst_n;
    reg [7:0] esp_rx_data;  reg esp_rx_valid;
    wire esp_tx_start;  wire [7:0] esp_tx_data;  wire esp_tx_busy;
    wire [63:0] model_key;  wire model_key_valid;

    model_key_unwrap #(.BYTE_CLKS(BYTE_CLKS), .REPLY_TIMEOUT_BYTES(100), .QUIET_BYTES(50)) dut (
        .clk(clk), .rst_n(rst_n),
        .esp_rx_data(esp_rx_data), .esp_rx_valid(esp_rx_valid),
        .esp_tx_start(esp_tx_start), .esp_tx_data(esp_tx_data), .esp_tx_busy(esp_tx_busy),
        .model_key(model_key), .model_key_valid(model_key_valid));

    // uart_tx-like busy: rises the cycle after start, lasts one byte time
    integer busy_cnt;
    assign esp_tx_busy = (busy_cnt != 0);
    always @(posedge clk) begin
        if (!rst_n) busy_cnt <= 0;
        else if (esp_tx_start) busy_cnt <= BYTE_CLKS;
        else if (busy_cnt != 0) busy_cnt <= busy_cnt - 1;
    end

    // log every byte the DUT transmits
    reg [7:0] tx_log [0:63];  integer tx_n = 0, rd = 0, errors = 0;
    always @(posedge clk) if (esp_tx_start) begin tx_log[tx_n] <= esp_tx_data; tx_n <= tx_n + 1; end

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
            repeat (2 * BYTE_CLKS) @(negedge clk);   // ESP turnaround: a real ESP cannot start
                                                     // answering before the request has been fully received
            send_byte(tag);
            for (i = 7; i >= 0; i = i - 1) send_byte(p[i*8 +: 8]);
            send_byte(c);
        end
    endtask

    initial begin
        rst_n = 0; esp_rx_valid = 0; esp_rx_data = 0;
        repeat (5) @(negedge clk);  rst_n = 1;

        expect_tx(8'h4B);                          // key request #1
        send_frame(8'h4B, ENC, 1);                 // corrupted checksum
        expect_tx(8'h15);                          // NAK
        repeat (BYTE_CLKS * 5) @(negedge clk);
        send_byte(8'h77);                          // stray byte inside quiet window: ignored
        expect_tx(8'h4B);                          // key request #2
        send_frame(8'h4B, ENC, 0);                 // good
        expect_tx(8'h06);                          // ACK

        expect_tx(8'h4E);                          // noise request #1
        send_frame(8'h4B, ENC, 0);                 // wrong TAG (valid checksum!)
        expect_tx(8'h15);                          // NAK
        expect_tx(8'h4E);                          // noise request #2
        // ...no reply: DUT must time out silently (no NAK) and ask again...
        expect_tx(8'h4E);                          // noise request #3
        send_frame(8'h4E, NOISE, 0);               // good
        expect_tx(8'h06);                          // ACK

        wait (model_key_valid);
        repeat (5) @(negedge clk);
        if (model_key !== KEY) begin $display("FAIL: model_key = %h, expected %h", model_key, KEY); errors = errors + 1; end
        else $display("OK  : model_key recovered = %h", model_key);
        if (tx_n !== 9) begin $display("FAIL: DUT sent %0d bytes in total, expected 9", tx_n); errors = errors + 1; end
        if (errors == 0) $display("PASS: acknowledged handshake incl. fault injection verified");
        else             $display("DONE with %0d failure(s)", errors);
        $finish;
    end
    initial begin #20_000_000; $display("FAIL: testbench timed out"); $finish; end
endmodule
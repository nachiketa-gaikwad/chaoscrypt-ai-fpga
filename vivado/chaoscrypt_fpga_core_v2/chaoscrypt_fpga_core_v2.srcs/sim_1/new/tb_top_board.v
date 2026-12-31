`timescale 1ns / 1ps

module tb_top_board;

    reg clk = 1'b0;
    always #5 clk = ~clk;            // 100 MHz board oscillator

    reg rst_n  = 1'b0;
    reg pc_rx  = 1'b1;               // UART lines idle high
    reg esp_rx = 1'b1;

    wire pc_tx, esp_tx;
    wire dbg_model_key_valid, dbg_weights_loaded, dbg_image_ready;
    wire dbg_pool2_ready, dbg_fc1_result_ready, dbg_result_valid;
    wire [3:0] dbg_argmax_digit;

    top_board dut (
        .clk(clk), .rst_n(rst_n),
        .pc_rx(pc_rx), .pc_tx(pc_tx),
        .esp_rx(esp_rx), .esp_tx(esp_tx),
        .dbg_model_key_valid(dbg_model_key_valid),
        .dbg_weights_loaded(dbg_weights_loaded),
        .dbg_image_ready(dbg_image_ready),
        .dbg_pool2_ready(dbg_pool2_ready),
        .dbg_fc1_result_ready(dbg_fc1_result_ready),
        .dbg_result_valid(dbg_result_valid),
        .dbg_argmax_digit(dbg_argmax_digit)
    );

    localparam real BIT_NS = 1.0e9 / 9600.0;   // 104166.67 ns per bit

    integer i;
    reg [7:0] rx_byte;

    initial begin
        #5_000_000;                            // 5 ms safety limit
        $display("FAIL: timeout - no byte seen on esp_tx");
        $finish;
    end

    initial begin
        #200 rst_n = 1'b1;                     // release the board button

        wait (dut.locked === 1'b1);
        $display("[%0t] MMCM locked", $time);

        wait (esp_tx === 1'b1);                // line idle before the start bit
        @(negedge esp_tx);                     // start bit begins
        $display("[%0t] start bit seen on esp_tx", $time);

        #(BIT_NS * 1.5);                       // middle of data bit 0
        for (i = 0; i < 8; i = i + 1) begin
            rx_byte[i] = esp_tx;               // LSB first
            #(BIT_NS);
        end

        if (esp_tx !== 1'b1)
            $display("FAIL: stop bit not high - baud rate mismatch");
        else if (rx_byte == 8'h4B)
            $display("PASS: received 0x4B at 9600 baud - 25 MHz clock, reset and UART divider all correct");
        else
            $display("FAIL: received 0x%02h, expected 0x4B", rx_byte);

        $finish;
    end

endmodule
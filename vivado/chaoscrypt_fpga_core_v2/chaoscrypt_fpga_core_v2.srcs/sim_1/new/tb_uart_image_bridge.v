`timescale 1ns / 1ps

// tb_uart_image_bridge
//
// Full end-to-end check: bit-bangs real serial frames onto uart_rx's rx pin
// (start bit, 8 data bits LSB-first, stop bit - exactly what the PC's UART
// hardware will produce), through uart_image_bridge, into image_buffer, then
// reads every pixel back out and checks it landed at the right address.
//
// uart_rx's CLK_FREQ/BAUD are overridden here to small values purely to keep
// simulation fast - the ratio (CLKS_PER_BIT) is what matters, not the real
// clock speed, and the bridge/image_buffer logic don't know or care about baud.

module tb_uart_image_bridge;

    parameter CLK_PERIOD  = 10;    // 100 MHz sim clock
    parameter TB_CLK_FREQ = 1000;
    parameter TB_BAUD     = 100;   // CLKS_PER_BIT = 10 -> fast sim, same ratio as real 100e6/115200

    localparam integer CLKS_PER_BIT_TB = TB_CLK_FREQ / TB_BAUD;

    reg clk = 0;
    reg rst_n;
    reg rx;

    wire [7:0] uart_data_out;
    wire       uart_data_valid;

    wire       img_start;
    wire       write_en;
    wire [7:0] bridge_data_in;
    wire       frame_done;
    wire [9:0] byte_count;

    wire        image_ready;
    wire signed [7:0] read_data;
    reg  [9:0]  read_addr;

    always #(CLK_PERIOD/2) clk = ~clk;

    uart_rx #(
        .CLK_FREQ(TB_CLK_FREQ),
        .BAUD(TB_BAUD)
    ) dut_uart (
        .clk(clk), .rst_n(rst_n), .rx(rx),
        .data_out(uart_data_out), .data_valid(uart_data_valid)
    );

    uart_image_bridge dut_bridge (
        .clk(clk), .rst_n(rst_n),
        .rx_data(uart_data_out), .rx_data_valid(uart_data_valid),
        .img_start(img_start), .write_en(write_en), .data_in(bridge_data_in),
        .image_ready(image_ready),
        .frame_done(frame_done), .byte_count(byte_count)
    );

    image_buffer dut_img (
        .clk(clk), .rst_n(rst_n),
        .img_start(img_start), .write_en(write_en), .data_in(bridge_data_in),
        .read_addr(read_addr), .read_data(read_data),
        .image_ready(image_ready)
    );

    // Sends one byte onto rx with correct start/stop bit timing, LSB first
    task send_byte(input [7:0] b);
        integer i;
        begin
            rx = 1'b0;                              // start bit
            repeat (CLKS_PER_BIT_TB) @(posedge clk);
            for (i = 0; i < 8; i = i + 1) begin
                rx = b[i];
                repeat (CLKS_PER_BIT_TB) @(posedge clk);
            end
            rx = 1'b1;                              // stop bit
            repeat (CLKS_PER_BIT_TB) @(posedge clk);
        end
    endtask

    integer j;
    integer errors;
    reg [7:0] expected [0:783];

    initial begin
        rst_n  = 0;
        rx     = 1'b1;   // idle high
        errors = 0;
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (5) @(posedge clk);

        // ---- Frame 1: sync byte + 784 sequential test values ----
        send_byte(8'hAA);   // sync byte - must NOT be written into image_buffer
        for (j = 0; j < 784; j = j + 1) begin
            expected[j] = j[7:0];
            send_byte(j[7:0]);
        end
        repeat (5) @(posedge clk);

        if (!image_ready) begin
            $display("FAIL: image_ready not asserted after 784 bytes");
            errors = errors + 1;
        end

        for (j = 0; j < 784; j = j + 1) begin
            read_addr = j[9:0];
            @(posedge clk); #1;
            if (read_data !== $signed(expected[j])) begin
                $display("FAIL: frame1 addr %0d expected %0d got %0d", j, $signed(expected[j]), read_data);
                errors = errors + 1;
            end
        end

        // ---- Frame 2: different pattern, confirms clean re-sync after a completed frame ----
        send_byte(8'hAA);
        for (j = 0; j < 784; j = j + 1) begin
            send_byte(8'd255 - j[7:0]);
        end
        repeat (5) @(posedge clk);

        read_addr = 10'd0;
        @(posedge clk); #1;
        if (read_data !== $signed(8'd255)) begin
            $display("FAIL: frame2 addr 0 expected %0d got %0d", $signed(8'd255), read_data);
            errors = errors + 1;
        end

        read_addr = 10'd783;
        @(posedge clk); #1;
        if (read_data !== $signed(8'd255 - 8'd783)) begin
            $display("FAIL: frame2 addr 783 expected %0d got %0d", $signed(8'd255-8'd783), read_data);
            errors = errors + 1;
        end

        if (errors == 0)
            $display("PASS: uart_rx -> uart_image_bridge -> image_buffer verified end-to-end, both frames correct");
        else
            $display("DONE with %0d failure(s)", errors);

        $finish;
    end

endmodule
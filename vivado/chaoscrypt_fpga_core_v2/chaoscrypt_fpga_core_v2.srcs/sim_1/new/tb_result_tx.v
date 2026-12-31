`timescale 1ns / 1ps

// tb_result_tx
//
// Drives fake FC2 accumulator values (as fc2_controller would hold them),
// pulses fc2_done, and decodes the real serial bitstream coming out of
// uart_tx's tx pin - exactly what the PC's UART receiver would see - to
// confirm the correct winning digit (0-9) comes through.

module tb_result_tx;

    parameter CLK_PERIOD  = 10;    // 100 MHz sim clock
    parameter TB_CLK_FREQ = 1000;
    parameter TB_BAUD     = 100;   // CLKS_PER_BIT = 10 -> fast sim, same ratio as real 100e6/115200

    localparam integer CLKS_PER_BIT_TB = TB_CLK_FREQ / TB_BAUD;

    reg clk = 0;
    reg rst_n;

    reg signed [31:0] acc0, acc1, acc2, acc3, acc4;
    reg signed [31:0] acc5, acc6, acc7, acc8, acc9;
    reg fc2_done;

    wire [3:0] argmax_idx;
    wire       tx_start;
    wire [7:0] tx_data;
    wire       tx_line;
    wire       tx_busy;

    always #(CLK_PERIOD/2) clk = ~clk;

    argmax10 dut_argmax (
        .acc0(acc0), .acc1(acc1), .acc2(acc2), .acc3(acc3), .acc4(acc4),
        .acc5(acc5), .acc6(acc6), .acc7(acc7), .acc8(acc8), .acc9(acc9),
        .argmax_idx(argmax_idx)
    );

    result_tx_ctrl dut_ctrl (
        .clk(clk), .rst_n(rst_n),
        .fc2_done(fc2_done), .argmax_idx(argmax_idx),
        .tx_start(tx_start), .tx_data(tx_data)
    );

    uart_tx #(
        .CLK_FREQ(TB_CLK_FREQ),
        .BAUD(TB_BAUD)
    ) dut_tx (
        .clk(clk), .rst_n(rst_n),
        .tx_start(tx_start), .tx_data(tx_data),
        .tx(tx_line), .tx_busy(tx_busy)
    );

    // Mimics a host UART receiver: waits for the start bit, samples the
    // middle of each of the 8 data bits, checks the stop bit, returns the byte.
    task receive_byte(output [7:0] b);
        integer i;
        begin
            @(negedge tx_line);                         // start bit begins
            repeat (CLKS_PER_BIT_TB / 2) @(posedge clk); // move to mid start-bit
            repeat (CLKS_PER_BIT_TB) @(posedge clk);     // skip to mid bit0
            for (i = 0; i < 8; i = i + 1) begin
                b[i] = tx_line;
                repeat (CLKS_PER_BIT_TB) @(posedge clk);
            end
            if (tx_line !== 1'b1)
                $display("FAIL: stop bit not high, got %b", tx_line);
        end
    endtask

    reg [7:0] got;
    integer errors;

    task run_case(
        input signed [31:0] a0, input signed [31:0] a1, input signed [31:0] a2,
        input signed [31:0] a3, input signed [31:0] a4, input signed [31:0] a5,
        input signed [31:0] a6, input signed [31:0] a7, input signed [31:0] a8,
        input signed [31:0] a9, input [3:0] expected_digit
    );
        begin
            acc0 = a0; acc1 = a1; acc2 = a2; acc3 = a3; acc4 = a4;
            acc5 = a5; acc6 = a6; acc7 = a7; acc8 = a8; acc9 = a9;
            @(posedge clk);
            fc2_done = 1'b1;
            @(posedge clk);
            fc2_done = 1'b0;

            receive_byte(got);

            if (got !== {4'b0000, expected_digit}) begin
                $display("FAIL: expected digit %0d, got byte %0d", expected_digit, got);
                errors = errors + 1;
            end else begin
                $display("OK: digit %0d received correctly", expected_digit);
            end

            repeat (5) @(posedge clk);
        end
    endtask

    initial begin
        rst_n    = 0;
        fc2_done = 0;
        acc0=0; acc1=0; acc2=0; acc3=0; acc4=0; acc5=0; acc6=0; acc7=0; acc8=0; acc9=0;
        errors = 0;
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (5) @(posedge clk);

        // Case 1: digit 2 clearly wins
        run_case(-340, 12, 890, -50, 3, -900, 44, 100, -12, 5, 4'd2);

        // Case 2: digit 9 wins (largest index, largest value)
        run_case(1, 2, 3, 4, 5, 6, 7, 8, 9, 1000, 4'd9);

        // Case 3: digit 0 wins (smallest index, must not be confused with "no winner")
        run_case(500, -1, -2, -3, -4, -5, -6, -7, -8, -9, 4'd0);

        // Case 4: negative numbers throughout, digit 6 wins
        run_case(-100, -50, -80, -90, -70, -60, -10, -40, -30, -20, 4'd6);

        if (errors == 0)
            $display("PASS: argmax10 -> result_tx_ctrl -> uart_tx verified end-to-end, all cases correct");
        else
            $display("DONE with %0d failure(s)", errors);

        $finish;
    end

endmodule
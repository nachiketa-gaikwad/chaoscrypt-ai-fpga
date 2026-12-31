`timescale 1ns / 1ps

module tb_uart_rx;

    localparam CLK_FREQ_SIM = 1_000_000;
    localparam BAUD_SIM     = 100_000;
    localparam CLKS_PER_BIT_SIM = CLK_FREQ_SIM / BAUD_SIM;  // = 10

    reg clk;
    initial clk = 0;
    always #5 clk = ~clk;

    reg rst_n;
    reg rx;
    wire [7:0] data_out;
    wire data_valid;

    integer errors, i, b;
    reg [7:0] test_bytes [0:3];
    reg [7:0] expected;

    uart_rx #(
        .CLK_FREQ(CLK_FREQ_SIM),
        .BAUD(BAUD_SIM)
    ) dut (
        .clk(clk), .rst_n(rst_n), .rx(rx),
        .data_out(data_out), .data_valid(data_valid)
    );

    task send_byte(input [7:0] b);
        integer bi;
        begin
            rx = 1'b0;                          // start bit
            repeat (CLKS_PER_BIT_SIM) @(posedge clk);
            for (bi = 0; bi < 8; bi = bi + 1) begin
                rx = b[bi];                     // LSB first
                repeat (CLKS_PER_BIT_SIM) @(posedge clk);
            end
            rx = 1'b1;                          // stop bit
            repeat (CLKS_PER_BIT_SIM) @(posedge clk);
        end
    endtask

    initial begin
        #100000;
        $display("GLOBAL TIMEOUT - stuck.");
        $finish;
    end

    initial begin
        rst_n = 0; rx = 1'b1; errors = 0;
        test_bytes[0] = 8'h41;   // 'A'
        test_bytes[1] = 8'hFF;
        test_bytes[2] = 8'h00;
        test_bytes[3] = 8'h5A;

        @(posedge clk); @(posedge clk);
        rst_n = 1;
        repeat (5) @(posedge clk);

        for (i = 0; i < 4; i = i + 1) begin
            send_byte(test_bytes[i]);
            // wait for data_valid pulse, with a bounded timeout
            b = 0;
            while (!data_valid && b < 50) begin
                @(posedge clk);
                b = b + 1;
            end
            if (data_out == test_bytes[i])
                $display("PASS: byte %0d  expected=%h  got=%h", i, test_bytes[i], data_out);
            else begin
                $display("FAIL: byte %0d  expected=%h  got=%h", i, test_bytes[i], data_out);
                errors = errors + 1;
            end
            repeat (5) @(posedge clk);   // idle gap between bytes
        end

        if (errors == 0)
            $display("ALL TESTS PASSED - uart_rx correctly receives all 4 test bytes.");
        else
            $display("%0d TEST(S) FAILED.", errors);

        $finish;
    end

endmodule
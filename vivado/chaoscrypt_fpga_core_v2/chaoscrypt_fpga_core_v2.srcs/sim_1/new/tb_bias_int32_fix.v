`timescale 1ns / 1ps

// tb_bias_int32_fix
//
// Verifies the one genuinely new piece of logic in the INT32 bias fix: that
// 4 streamed bytes correctly assemble into the right little-endian INT32
// value, in all three places it was added (conv1_weight_buffer,
// conv2_weight_buffer, fc1_controller). Drives each module directly with
// known byte sequences and checks the read-back value.

module tb_bias_int32_fix;

    parameter CLK_PERIOD = 10;
    reg clk = 0;
    always #(CLK_PERIOD/2) clk = ~clk;

    reg rst_n;
    integer errors;

    // ---------------- conv1_weight_buffer ----------------
    reg  [7:0] c1_data;
    reg        c1_valid;
    reg  [2:0] c1_layer;
    reg  [7:0] c1_w_addr;
    wire signed [7:0]  c1_w_data;
    reg  [3:0] c1_b_addr;
    wire signed [31:0] c1_b_data;
    wire c1_ready;

    conv1_weight_buffer dut1 (
        .clk(clk), .rst_n(rst_n),
        .decrypted_weight(c1_data), .weight_valid(c1_valid), .current_layer(c1_layer),
        .w_read_addr(c1_w_addr), .w_read_data(c1_w_data),
        .b_read_addr(c1_b_addr), .b_read_data(c1_b_data),
        .conv1_ready(c1_ready)
    );

    // ---------------- conv2_weight_buffer ----------------
    reg  [7:0] c2_data;
    reg        c2_valid;
    reg  [2:0] c2_layer;
    reg  [12:0] c2_w_addr;
    wire signed [7:0]  c2_w_data;
    reg  [4:0] c2_b_addr;
    wire signed [31:0] c2_b_data;
    wire c2_ready;

    conv2_weight_buffer dut2 (
        .clk(clk), .rst_n(rst_n),
        .decrypted_weight(c2_data), .weight_valid(c2_valid), .current_layer(c2_layer),
        .w_read_addr(c2_w_addr), .w_read_data(c2_w_data),
        .b_read_addr(c2_b_addr), .b_read_data(c2_b_data),
        .conv2_ready(c2_ready)
    );

    // ---------------- fc1_controller ----------------
    reg  [7:0] f1_data;
    reg        f1_valid;
    reg  [2:0] f1_layer;
    reg  [5:0] f1_read_addr;
    wire signed [31:0] f1_read_data;
    wire f1_done;

    fc1_controller dut3 (
        .clk(clk), .rst_n(rst_n),
        .decrypted_weight(f1_data), .weight_valid(f1_valid), .current_layer(f1_layer),
        .read_addr(f1_read_addr), .read_data(f1_read_data),
        .fc1_done(f1_done)
    );

    // Sends one little-endian INT32 value as 4 bytes (B0 first = LSB),
    // one task per module under test since each has its own port names
    task send_c1(input [31:0] value);
        integer i;
        begin
            for (i = 0; i < 4; i = i + 1) begin
                @(posedge clk);
                c1_data  = value[i*8 +: 8];
                c1_valid = 1'b1;
                @(posedge clk);
                c1_valid = 1'b0;
            end
        end
    endtask

    task send_c2(input [31:0] value);
        integer i;
        begin
            for (i = 0; i < 4; i = i + 1) begin
                @(posedge clk);
                c2_data  = value[i*8 +: 8];
                c2_valid = 1'b1;
                @(posedge clk);
                c2_valid = 1'b0;
            end
        end
    endtask

    task send_f1(input [31:0] value);
        integer i;
        begin
            for (i = 0; i < 4; i = i + 1) begin
                @(posedge clk);
                f1_data  = value[i*8 +: 8];
                f1_valid = 1'b1;
                @(posedge clk);
                f1_valid = 1'b0;
            end
        end
    endtask

    // Test values - mix of positive, negative (as INT32), and edge values
    reg signed [31:0] test_vals [0:2];

    initial begin
        test_vals[0] = 32'sd12345;          // ordinary positive
        test_vals[1] = -32'sd98765;         // negative, exercises sign bit correctly
        test_vals[2] = 32'sh7FFFFFFF;       // max positive INT32

        rst_n = 0;
        c1_data = 0; c1_valid = 0; c1_layer = 3'd0; c1_w_addr = 0; c1_b_addr = 0;
        c2_data = 0; c2_valid = 0; c2_layer = 3'd0; c2_w_addr = 0; c2_b_addr = 0;
        f1_data = 0; f1_valid = 0; f1_layer = 3'd0; f1_read_addr = 0;
        errors = 0;
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (5) @(posedge clk);

        // ---- conv1_weight_buffer: write test_vals[0..2] to bias indices 0,1,2 ----
        c1_layer = 3'd1;
        send_c1(test_vals[0]);
        send_c1(test_vals[1]);
        send_c1(test_vals[2]);
        repeat (2) @(posedge clk);

        c1_b_addr = 4'd0; #1;
        if (c1_b_data !== test_vals[0]) begin
            $display("FAIL: conv1_weight_buffer bias[0] expected %0d got %0d", test_vals[0], c1_b_data);
            errors = errors + 1;
        end else $display("OK: conv1_weight_buffer bias[0] = %0d", c1_b_data);

        c1_b_addr = 4'd1; #1;
        if (c1_b_data !== test_vals[1]) begin
            $display("FAIL: conv1_weight_buffer bias[1] expected %0d got %0d", test_vals[1], c1_b_data);
            errors = errors + 1;
        end else $display("OK: conv1_weight_buffer bias[1] = %0d", c1_b_data);

        c1_b_addr = 4'd2; #1;
        if (c1_b_data !== test_vals[2]) begin
            $display("FAIL: conv1_weight_buffer bias[2] expected %0d got %0d", test_vals[2], c1_b_data);
            errors = errors + 1;
        end else $display("OK: conv1_weight_buffer bias[2] = %0d", c1_b_data);

        // ---- conv2_weight_buffer: same 3 values at bias indices 0,1,2 ----
        c2_layer = 3'd3;
        send_c2(test_vals[0]);
        send_c2(test_vals[1]);
        send_c2(test_vals[2]);
        repeat (2) @(posedge clk);

        c2_b_addr = 5'd0; #1;
        if (c2_b_data !== test_vals[0]) begin
            $display("FAIL: conv2_weight_buffer bias[0] expected %0d got %0d", test_vals[0], c2_b_data);
            errors = errors + 1;
        end else $display("OK: conv2_weight_buffer bias[0] = %0d", c2_b_data);

        c2_b_addr = 5'd2; #1;
        if (c2_b_data !== test_vals[2]) begin
            $display("FAIL: conv2_weight_buffer bias[2] expected %0d got %0d", test_vals[2], c2_b_data);
            errors = errors + 1;
        end else $display("OK: conv2_weight_buffer bias[2] = %0d", c2_b_data);

        // ---- fc1_controller: layer_5 bias adds directly onto acc[] which
        // starts at 0 (from power-on reset, never touched layer_4 in this
        // test), so acc[j] after bias addition should equal the bias value ----
        f1_layer = 3'd5;
        send_f1(test_vals[0]);   // -> acc[0]
        send_f1(test_vals[1]);   // -> acc[1]
        send_f1(test_vals[2]);   // -> acc[2]
        repeat (2) @(posedge clk);

        f1_read_addr = 6'd0; @(posedge clk); #1;
        if (f1_read_data !== test_vals[0]) begin
            $display("FAIL: fc1_controller acc[0] expected %0d got %0d", test_vals[0], f1_read_data);
            errors = errors + 1;
        end else $display("OK: fc1_controller acc[0] = %0d", f1_read_data);

        f1_read_addr = 6'd1; @(posedge clk); #1;
        if (f1_read_data !== test_vals[1]) begin
            $display("FAIL: fc1_controller acc[1] expected %0d got %0d", test_vals[1], f1_read_data);
            errors = errors + 1;
        end else $display("OK: fc1_controller acc[1] = %0d", f1_read_data);

        if (errors == 0)
            $display("PASS: INT32 bias byte-assembly verified correct in all three buffers (conv1/conv2/fc1)");
        else
            $display("DONE with %0d failure(s)", errors);

        $finish;
    end

endmodule
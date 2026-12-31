`timescale 1ns / 1ps

// pool2_output_buffer
//
// Holds Pool2's 800 real (5x5x32, flattened) requantized INT8 activations
// for FC1 to consume. Structurally identical to conv2_input_buffer.v.
//
// FLATTEN ORDER ASSUMPTION (needs Aarya's confirmation - see top_module.v
// header): write order is exactly the order pool2's pool_valid pulses
// arrive in, which follows (row*5+col)*32+f - row-major, channel-fastest,
// matching the addressing convention used everywhere else in this design
// (Conv1/Conv2 weight addressing, image_buffer). If Aarya's FC1 weight
// matrix assumes a different flatten order, only this buffer's write
// ordering (i.e. what feeds write_en/data_in at the top_module level)
// would need revisiting - not this file itself.

module pool2_output_buffer (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        buf_start,
    input  wire        write_en,
    input  wire signed [7:0] data_in,

    input  wire [9:0]  read_addr,
    output reg  signed [7:0] read_data,

    output reg          buf_ready
);

    (* ram_style = "block" *) reg signed [7:0] pool2_buf [0:799];
    reg [9:0] w_idx;

    always @(posedge clk) begin
        if (write_en)
            pool2_buf[w_idx] <= data_in;
        read_data <= pool2_buf[read_addr];
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            w_idx <= 0;
            buf_ready <= 0;
        end else begin
            if (buf_start) begin
                w_idx <= 0;
                buf_ready <= 0;
            end else if (write_en) begin
                if (w_idx == 10'd799) buf_ready <= 1'b1;
                w_idx <= w_idx + 10'd1;
            end
        end
    end

endmodule
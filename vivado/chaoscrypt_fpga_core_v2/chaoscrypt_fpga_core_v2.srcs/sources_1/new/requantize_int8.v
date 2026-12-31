`timescale 1ns / 1ps

// requantize_int8
//
// Generic M/2^N requantizer: takes a raw INT32 accumulator value and
// rescales it to INT8 via round(raw * M / 2^N), saturating to [-128,127].
// M and N are parameters specifically so a revised scale from Aarya later
// is a ONE-LINE change at the instantiation site, never a logic change.
//
// Used at three boundaries:
//   Conv1 -> Pool1 INT8 (= Conv2 input): M=4707, N=20
//   Conv2 -> Pool2 INT8 (= FC1 input)  : M=917,  N=19
//   FC1 acc -> INT8 (= FC2 input)      : M=1171, N=20
// (final values from Aarya's validation package; kept as parameters so a
// future change never touches this module's logic)
//
// 1-cycle latency: valid_in this cycle -> data_out/valid_out next cycle.

module requantize_int8 #(
    parameter M = 1,
    parameter N = 0
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire signed [31:0] raw_in,
    input  wire                valid_in,

    output reg  signed [7:0]  data_out,
    output reg                 valid_out
);

    localparam signed [63:0] ROUND_BIAS = (N > 0) ? (64'sd1 <<< (N-1)) : 64'sd0;
    localparam signed [63:0] INT8_MAX   = 64'sd127;
    localparam signed [63:0] INT8_MIN   = -64'sd128;

    // NOTE: M is zero-extended (assumed non-negative) - matches all three
    // real scale values (23107, 12343, 11499), all positive by construction.
    wire signed [63:0] product = $signed({{32{raw_in[31]}}, raw_in}) * $signed({32'd0, M[31:0]});
    wire signed [63:0] shifted = (product + ROUND_BIAS) >>> N;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            data_out  <= 8'sd0;
            valid_out <= 1'b0;
        end else begin
            valid_out <= valid_in;   // pass the pulse through with matching 1-cycle latency

            if (valid_in) begin
                if (shifted > INT8_MAX)
                    data_out <= 8'sd127;
                else if (shifted < INT8_MIN)
                    data_out <= -8'sd128;
                else
                    data_out <= shifted[7:0];
            end
        end
    end

endmodule
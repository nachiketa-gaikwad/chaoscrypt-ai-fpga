`timescale 1ns / 1ps

module pool2 (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        conv_valid,
    input  wire signed [31:0] conv_out,
    input  wire [3:0]  out_row,   // 0-10 (from conv2_compute_engine)
    input  wire [3:0]  out_col,   // 0-10
    input  wire [4:0]  out_f,     // 0-31

    output reg  signed [31:0] pool_out,
    output reg          pool_valid,
    output reg  [2:0]   pool_row,   // 0-4
    output reg  [2:0]   pool_col,   // 0-4
    output reg  [4:0]   pool_f,     // 0-31
    output reg           pool2_done
);

    // Line buffer: one full relevant row (columns 0-9 only) x 32 filters
    reg signed [31:0] line_buf [0:319];   // addr = col*32 + f
    reg signed [31:0] col_buf  [0:31];    // temp hold for left column of a pair

    function signed [31:0] smax(input signed [31:0] a, input signed [31:0] b);
        smax = (a > b) ? a : b;
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pool_valid <= 1'b0;
            pool2_done <= 1'b0;
        end else begin
            pool_valid <= 1'b0;

            // Row 10 and column 10 are cropped (11 is odd, stride-2 pool drops
            // the trailing row/column - standard valid-padding MaxPool behavior)
            if (conv_valid && out_row != 4'd10 && out_col != 4'd10) begin
                if (out_row[0] == 1'b0) begin
                    line_buf[out_col*32 + out_f] <= conv_out;
                end else begin
                    if (out_col[0] == 1'b0) begin
                        col_buf[out_f] <= conv_out;
                    end else begin
                        pool_out <= smax(
                                        smax(col_buf[out_f], conv_out),
                                        smax(line_buf[(out_col-1)*32 + out_f],
                                             line_buf[out_col*32 + out_f])
                                    );
                        pool_valid <= 1'b1;
                        pool_row   <= out_row >> 1;
                        pool_col   <= out_col >> 1;
                        pool_f     <= out_f;

                        if (out_row == 4'd9 && out_col == 4'd9 && out_f == 5'd31)
                            pool2_done <= 1'b1;
                    end
                end
            end
        end
    end

endmodule
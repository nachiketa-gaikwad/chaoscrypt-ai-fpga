`timescale 1ns / 1ps

module pool1 (
    input  wire        clk,
    input  wire        rst_n,

    // From conv1_compute_engine
    input  wire        conv_valid,
    input  wire signed [31:0] conv_out,
    input  wire [4:0]  out_row,   // 0-25
    input  wire [4:0]  out_col,   // 0-25
    input  wire [3:0]  out_f,     // 0-15

    output reg  signed [31:0] pool_out,
    output reg          pool_valid,
    output reg  [3:0]   pool_row,   // 0-12
    output reg  [3:0]   pool_col,   // 0-12
    output reg  [3:0]   pool_f,     // 0-15
    output reg           pool1_done
);

    // Line buffer: holds one full even row's worth of Conv1 output
    // (26 columns x 16 filters), addressed as col*16+f
    reg signed [31:0] line_buf [0:415];
    reg signed [31:0] col_buf  [0:15];   // temp hold for the left column of a pair

    function signed [31:0] smax(input signed [31:0] a, input signed [31:0] b);
        smax = (a > b) ? a : b;
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pool_valid <= 1'b0;
            pool1_done <= 1'b0;
        end else begin
            pool_valid <= 1'b0;

            if (conv_valid) begin
                if (out_row[0] == 1'b0) begin
                    // Even row: just buffer it, no pooled output yet
                    line_buf[out_col*16 + out_f] <= conv_out;
                end else begin
                    // Odd row
                    if (out_col[0] == 1'b0) begin
                        // Even column: left half of the pair, hold it
                        col_buf[out_f] <= conv_out;
                    end else begin
                        // Odd column: right half of the pair - emit pooled output
                        pool_out <= smax(
                                        smax(col_buf[out_f], conv_out),
                                        smax(line_buf[(out_col-1)*16 + out_f],
                                             line_buf[out_col*16 + out_f])
                                    );
                        pool_valid <= 1'b1;
                        pool_row   <= out_row >> 1;
                        pool_col   <= out_col >> 1;
                        pool_f     <= out_f;

                        if (out_row == 5'd25 && out_col == 5'd25 && out_f == 4'd15)
                            pool1_done <= 1'b1;
                    end
                end
            end
        end
    end

endmodule
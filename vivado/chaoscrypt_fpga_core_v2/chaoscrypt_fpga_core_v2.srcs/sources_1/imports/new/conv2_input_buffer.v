`timescale 1ns / 1ps

module conv2_input_buffer (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        buf_start,
    input  wire        write_en,
    input  wire signed [7:0] data_in,

    input  wire [11:0] read_addr,
    output reg  signed [7:0] read_data,

    output reg          buf_ready
);

    (* ram_style = "block" *) reg signed [7:0] act_buf [0:2703];
    reg [11:0] w_idx;

    always @(posedge clk) begin
        if (write_en)
            act_buf[w_idx] <= data_in;
        read_data <= act_buf[read_addr];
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
                if (w_idx == 12'd2703) buf_ready <= 1'b1;
                w_idx <= w_idx + 12'd1;
            end
        end
    end

endmodule
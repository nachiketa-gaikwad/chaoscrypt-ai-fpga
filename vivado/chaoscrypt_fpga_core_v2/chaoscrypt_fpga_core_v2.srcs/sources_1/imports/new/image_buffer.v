`timescale 1ns / 1ps

module image_buffer (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        img_start,   // pulse: begin new image capture, resets write index
    input  wire        write_en,    // pulse: write data_in at current index, then advance
    input  wire [7:0]  data_in,

    input  wire [9:0]  read_addr,   // 0-783, addr = row*28 + col
    output wire signed [7:0] read_data,

    output reg          image_ready // 1 once all 784 bytes received
);

    reg signed [7:0] img_buf [0:783];
    reg [9:0] w_idx;

    assign read_data = img_buf[read_addr];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            w_idx <= 10'd0;
            image_ready <= 1'b0;
        end else begin
            if (img_start) begin
                w_idx <= 10'd0;
                image_ready <= 1'b0;
            end else if (write_en) begin
                img_buf[w_idx] <= data_in;
                if (w_idx == 10'd783) image_ready <= 1'b1;
                w_idx <= w_idx + 10'd1;
            end
        end
    end

endmodule
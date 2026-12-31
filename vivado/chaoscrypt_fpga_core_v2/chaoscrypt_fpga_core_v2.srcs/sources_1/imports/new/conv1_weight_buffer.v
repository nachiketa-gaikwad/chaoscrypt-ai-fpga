`timescale 1ns / 1ps

// conv1_weight_buffer.v - UPDATED: bias storage widened from 16x INT8 to
// 16x INT32 (Aarya's audit: Conv1 bias values overflow INT8 by 25.5x).
// Weight-side logic (w0_buf, w_idx, w_read_data) is COMPLETELY UNCHANGED.
// Bias bytes now arrive 4-at-a-time per output filter; assembled
// little-endian per the locked spec: [B0,B1,B2,B3] -> int32 =
// B0 + B1<<8 + B2<<16 + B3<<24 (B0 arrives first, is the LSB byte).

module conv1_weight_buffer (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [7:0]  decrypted_weight,
    input  wire        weight_valid,
    input  wire [2:0]  current_layer,   // 0 = Conv1 weights, 1 = Conv1 bias

    // Combinational read ports for the compute stage
    input  wire [7:0]  w_read_addr,     // 0-143, formula: (kh*3+kw)*16 + f
    output wire signed [7:0] w_read_data,
    input  wire [3:0]  b_read_addr,     // 0-15, filter index f
    output wire signed [31:0] b_read_data,   // WIDENED: was signed [7:0]

    output reg          conv1_ready     // 1 once both weights and bias are fully loaded
);

    reg signed [7:0]  w0_buf [0:143];
    reg signed [31:0] b0_buf [0:15];        // WIDENED: was signed [7:0] [0:15]

    reg [7:0] w_idx;
    reg [5:0] b_idx;                        // WIDENED: 0-63 byte position (was 0-15)
    reg [31:0] bias_accum;                  // NEW: assembles 4 bytes into one INT32
    reg [3:0] prev_layer_track;
    reg w0_loaded, b0_loaded;

    assign w_read_data = w0_buf[w_read_addr];
    assign b_read_data = b0_buf[b_read_addr];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            w_idx <= 0; b_idx <= 0;
            w0_loaded <= 0; b0_loaded <= 0; conv1_ready <= 0;
            prev_layer_track <= 0;
            bias_accum <= 32'd0;
        end else begin
            // Reset the write index once, right when each layer begins
            if (current_layer == 3'd0 && prev_layer_track != 3'd0) begin
                w_idx <= 0;
                w0_loaded <= 0;
            end
            if (current_layer == 3'd1 && prev_layer_track != 3'd1) begin
                b_idx <= 0;
                b0_loaded <= 0;
            end

            if (weight_valid && current_layer == 3'd0) begin
                w0_buf[w_idx] <= decrypted_weight;
                if (w_idx == 8'd143) w0_loaded <= 1'b1;
                w_idx <= w_idx + 8'd1;
            end

            // UPDATED: assemble 4 incoming bytes (little-endian) into one
            // INT32 bias value, write it once every 4th byte
            if (weight_valid && current_layer == 3'd1) begin
                case (b_idx[1:0])
                    2'd0: bias_accum[7:0]   <= decrypted_weight;
                    2'd1: bias_accum[15:8]  <= decrypted_weight;
                    2'd2: bias_accum[23:16] <= decrypted_weight;
                    2'd3: begin
                        bias_accum[31:24] <= decrypted_weight;
                        b0_buf[b_idx[5:2]] <= {decrypted_weight, bias_accum[23:0]};
                    end
                endcase

                if (b_idx == 6'd63) b0_loaded <= 1'b1;
                b_idx <= b_idx + 6'd1;
            end

            conv1_ready <= w0_loaded && b0_loaded;
            prev_layer_track <= current_layer;
        end
    end

endmodule
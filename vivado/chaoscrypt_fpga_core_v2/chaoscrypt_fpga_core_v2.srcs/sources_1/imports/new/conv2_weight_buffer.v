`timescale 1ns / 1ps

// conv2_weight_buffer.v - UPDATED: bias storage widened from 32x INT8 to
// 32x INT32 (Aarya's audit: Conv2 bias values overflow INT8 by 19.4x).
// Weight-side logic (w2_buf, w_idx, the registered-read BRAM-inference
// pattern) is COMPLETELY UNCHANGED - same no-reset memory block that
// synthesizes to real Block RAM.

module conv2_weight_buffer (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [7:0]  decrypted_weight,
    input  wire        weight_valid,
    input  wire [2:0]  current_layer,
    input  wire [12:0] w_read_addr,
    output reg  signed [7:0] w_read_data,
    input  wire [4:0]  b_read_addr,
    output wire signed [31:0] b_read_data,   // WIDENED: was signed [7:0]
    output reg          conv2_ready
);

    reg signed [7:0]  w2_buf [0:4607];
    reg signed [31:0] b2_buf [0:31];        // WIDENED: was signed [7:0] [0:31]

    reg [12:0] w_idx;
    reg [7:0]  b_idx;                       // WIDENED: 0-127 byte position (was 0-31)
    reg [31:0] bias_accum;                  // NEW: assembles 4 bytes into one INT32
    reg [3:0]  prev_layer_track;
    reg w2_loaded, b2_loaded;

    assign b_read_data = b2_buf[b_read_addr];

    // ---- Memory write+read process: NO reset here, ever. This isolation
    // is what allows Vivado to infer real Block RAM instead of registers. ----
    always @(posedge clk) begin
        if (weight_valid && current_layer == 3'd2)
            w2_buf[w_idx] <= decrypted_weight;
        w_read_data <= w2_buf[w_read_addr];

        // UPDATED: assemble 4 incoming bytes (little-endian) into one INT32
        // bias value, write it once every 4th byte. Kept in this same
        // no-reset block since it's the natural home for b2_buf writes.
        if (weight_valid && current_layer == 3'd3) begin
            case (b_idx[1:0])
                2'd0: bias_accum[7:0]   <= decrypted_weight;
                2'd1: bias_accum[15:8]  <= decrypted_weight;
                2'd2: bias_accum[23:16] <= decrypted_weight;
                2'd3: begin
                    bias_accum[31:24] <= decrypted_weight;
                    b2_buf[b_idx[7:2]] <= {decrypted_weight, bias_accum[23:0]};
                end
            endcase
        end
    end

    // ---- All control/counter logic: reset lives here instead ----
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            w_idx <= 0; b_idx <= 0;
            w2_loaded <= 0; b2_loaded <= 0; conv2_ready <= 0;
            prev_layer_track <= 0;
        end else begin
            if (current_layer == 3'd2 && prev_layer_track != 3'd2) begin
                w_idx <= 0;
                w2_loaded <= 0;
            end
            if (current_layer == 3'd3 && prev_layer_track != 3'd3) begin
                b_idx <= 0;
                b2_loaded <= 0;
            end

            if (weight_valid && current_layer == 3'd2) begin
                if (w_idx == 13'd4607) w2_loaded <= 1'b1;
                w_idx <= w_idx + 13'd1;
            end

            // UPDATED: b_idx now counts 0-127 bytes instead of 0-31
            if (weight_valid && current_layer == 3'd3) begin
                if (b_idx == 8'd127) b2_loaded <= 1'b1;
                b_idx <= b_idx + 8'd1;
            end

            conv2_ready <= w2_loaded && b2_loaded;
            prev_layer_track <= current_layer;
        end
    end

endmodule
`timescale 1ns / 1ps

// fc1_controller.v - UPDATED: FC1 bias addition (layer_5) now assembles 4
// streamed bytes into one INT32 value before adding to the accumulator
// (Aarya's audit: FC1 bias values overflow INT8 by 4.05x). Weight-side
// accumulation (layer_4) is COMPLETELY UNCHANGED.

module fc1_controller (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [7:0]  decrypted_weight,
    input  wire        weight_valid,
    input  wire [2:0]  current_layer,   // 4 = FC1 weights, 5 = FC1 bias

    // Read port - matches later chaining into fc2_controller
    input  wire [5:0]  read_addr,       // 0-63
    output reg  signed [31:0] read_data, // registered, 1-cycle latency

    output reg  fc1_done
);

    // Fixed test activation: activation[i] = (i mod 20) + 1, for i = 0..799
    function signed [7:0] activation_lut(input [9:0] idx);
        activation_lut = (idx % 10'd20) + 1;
    endfunction

    reg [9:0] i_ctr;   // input index 0-799
    reg [6:0] j_ctr;   // output index 0-63 (7 bits: needs to hold 0-63, and also detect "just wrapped past 63")

    reg signed [31:0] acc [0:63];   // internal accumulator array
    integer k;

    wire signed [7:0]  w_signed = decrypted_weight;
    wire signed [7:0]  a_signed = activation_lut(i_ctr);
    wire signed [15:0] product  = w_signed * a_signed;

    reg [3:0] prev_layer_track;

    // NEW: byte position (0-3) within the current output's 4-byte bias value
    reg [1:0]  bias_byte_ctr;
    reg [31:0] bias_accum;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (k = 0; k < 64; k = k + 1) acc[k] <= 0;
            i_ctr <= 0; j_ctr <= 0; fc1_done <= 0;
            prev_layer_track <= 0;
            read_data <= 0;
            bias_byte_ctr <= 0;
            bias_accum <= 32'd0;
        end else begin
            fc1_done <= 1'b0;

            // Reset accumulators once, right when layer_4 weights begin
            if (current_layer == 3'd4 && prev_layer_track != 3'd4) begin
                for (k = 0; k < 64; k = k + 1) acc[k] <= 0;
                i_ctr <= 0; j_ctr <= 0;
            end

            // NEW: reset the bias byte counter once, right when layer_5 begins
            if (current_layer == 3'd5 && prev_layer_track != 3'd5) begin
                bias_byte_ctr <= 0;
            end

            if (weight_valid && current_layer == 3'd4) begin
                acc[j_ctr] <= acc[j_ctr] + product;

                if (j_ctr == 7'd63) begin
                    j_ctr <= 7'd0;
                    i_ctr <= i_ctr + 10'd1;
                end else begin
                    j_ctr <= j_ctr + 7'd1;
                end
            end

            // UPDATED: bias addition, layer_5 - assemble 4 bytes (little-endian)
            // into one INT32 value, add it once every 4th byte, then advance
            // to the next output j
            if (weight_valid && current_layer == 3'd5) begin
                case (bias_byte_ctr)
                    2'd0: bias_accum[7:0]   <= decrypted_weight;
                    2'd1: bias_accum[15:8]  <= decrypted_weight;
                    2'd2: bias_accum[23:16] <= decrypted_weight;
                    2'd3: begin
                        bias_accum[31:24] <= decrypted_weight;
                        acc[j_ctr] <= acc[j_ctr] + $signed({decrypted_weight, bias_accum[23:0]});
                    end
                endcase

                if (bias_byte_ctr == 2'd3) begin
                    bias_byte_ctr <= 2'd0;
                    if (j_ctr == 7'd63) begin
                        fc1_done <= 1'b1;   // last bias just added
                    end
                    j_ctr <= j_ctr + 7'd1;
                end else begin
                    bias_byte_ctr <= bias_byte_ctr + 2'd1;
                end
            end

            // Registered read port
            read_data <= acc[read_addr];

            prev_layer_track <= current_layer;
        end
    end

endmodule
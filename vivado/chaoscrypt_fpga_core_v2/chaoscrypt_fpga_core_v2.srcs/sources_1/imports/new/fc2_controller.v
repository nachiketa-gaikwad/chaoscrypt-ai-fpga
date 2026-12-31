`timescale 1ns / 1ps

module fc2_controller (
    input  wire        clk,
    input  wire        rst_n,

    // From weight_stream_fsm
    input  wire [7:0]  decrypted_weight,
    input  wire        weight_valid,
    input  wire [2:0]  current_layer,   // 6 = FC2 weights, 7 = FC2 bias

    output reg  signed [31:0] acc0, acc1, acc2, acc3, acc4,
    output reg  signed [31:0] acc5, acc6, acc7, acc8, acc9,
    output reg  fc2_done
);

    // Fixed test activation vector: activation[i] = i + 1  (i = 0..63)
    // Real activations will come from the previous layer's output later.
    function signed [7:0] activation_lut(input [6:0] idx);
        activation_lut = idx + 1;
    endfunction

    reg [6:0] i_ctr;   // input index 0-63 (for layer_6 weights)
    reg [3:0] j_ctr;   // output index 0-9  (for layer_6 weights, and layer_7 bias)

    wire signed [7:0]  w_signed = decrypted_weight;      // reinterpret as signed
    wire signed [7:0]  a_signed = activation_lut(i_ctr);
    wire signed [15:0] product  = w_signed * a_signed;

    reg [3:0] prev_layer_track; // simple edge-detect helper for layer entry

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc0 <= 0; acc1 <= 0; acc2 <= 0; acc3 <= 0; acc4 <= 0;
            acc5 <= 0; acc6 <= 0; acc7 <= 0; acc8 <= 0; acc9 <= 0;
            i_ctr <= 0; j_ctr <= 0; fc2_done <= 0;
            prev_layer_track <= 0;
        end else begin
            fc2_done <= 1'b0;

            // Reset accumulators once, right when layer_6 weights begin
            if (current_layer == 3'd6 && prev_layer_track != 3'd6) begin
                acc0 <= 0; acc1 <= 0; acc2 <= 0; acc3 <= 0; acc4 <= 0;
                acc5 <= 0; acc6 <= 0; acc7 <= 0; acc8 <= 0; acc9 <= 0;
                i_ctr <= 0; j_ctr <= 0;
            end

            if (weight_valid && current_layer == 3'd6) begin
                case (j_ctr)
                    4'd0: acc0 <= acc0 + product;
                    4'd1: acc1 <= acc1 + product;
                    4'd2: acc2 <= acc2 + product;
                    4'd3: acc3 <= acc3 + product;
                    4'd4: acc4 <= acc4 + product;
                    4'd5: acc5 <= acc5 + product;
                    4'd6: acc6 <= acc6 + product;
                    4'd7: acc7 <= acc7 + product;
                    4'd8: acc8 <= acc8 + product;
                    4'd9: acc9 <= acc9 + product;
                endcase

                if (j_ctr == 4'd9) begin
                    j_ctr <= 4'd0;
                    i_ctr <= i_ctr + 7'd1;
                end else begin
                    j_ctr <= j_ctr + 4'd1;
                end
            end

            // Bias addition - layer_7, one bias byte per output, added once
            if (weight_valid && current_layer == 3'd7) begin
                case (j_ctr)
                    4'd0: acc0 <= acc0 + $signed(decrypted_weight);
                    4'd1: acc1 <= acc1 + $signed(decrypted_weight);
                    4'd2: acc2 <= acc2 + $signed(decrypted_weight);
                    4'd3: acc3 <= acc3 + $signed(decrypted_weight);
                    4'd4: acc4 <= acc4 + $signed(decrypted_weight);
                    4'd5: acc5 <= acc5 + $signed(decrypted_weight);
                    4'd6: acc6 <= acc6 + $signed(decrypted_weight);
                    4'd7: acc7 <= acc7 + $signed(decrypted_weight);
                    4'd8: acc8 <= acc8 + $signed(decrypted_weight);
                    4'd9: begin
                        acc9 <= acc9 + $signed(decrypted_weight);
                        fc2_done <= 1'b1;   // last bias just added
                    end
                endcase
                j_ctr <= j_ctr + 4'd1;
            end

            prev_layer_track <= current_layer;
        end
    end

endmodule
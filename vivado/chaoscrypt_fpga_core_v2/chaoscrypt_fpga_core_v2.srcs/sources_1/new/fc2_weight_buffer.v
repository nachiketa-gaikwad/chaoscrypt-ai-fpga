`timescale 1ns / 1ps

// fc2_weight_buffer
//
// Passively stores FC2's 640 weight bytes (64x10, layer_6) and 10 INT8
// bias values (layer_7, unchanged per Aarya's audit - FC2 bias fits INT8).
// Registered-read pattern used for consistency with the rest of the design
// even though this array is small enough that it wouldn't strictly need it.
//
// w_read_addr formula: i*10+j (i=0-63 input index, j=0-9 output index) -
// matches the original fc2_controller.v's streaming order exactly.

module fc2_weight_buffer (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [7:0]  decrypted_weight,
    input  wire        weight_valid,
    input  wire [2:0]  current_layer,   // 6 = FC2 weights, 7 = FC2 bias

    input  wire [9:0]  w_read_addr,     // 0-639, formula: i*10+j
    output reg  signed [7:0] w_read_data,

    input  wire [3:0]  b_read_addr,     // 0-9
    output wire signed [7:0] b_read_data,

    output reg           fc2_weights_ready
);

    (* ram_style = "block" *) reg signed [7:0] w_buf [0:639];
    reg signed [7:0] b_buf [0:9];

    reg [9:0] w_idx;
    reg [3:0] b_idx;
    reg [3:0] prev_layer_track;
    reg w_loaded, b_loaded;

    assign b_read_data = b_buf[b_read_addr];

    // ---- Memory write+read process: NO reset here, ever ----
    always @(posedge clk) begin
        if (weight_valid && current_layer == 3'd6)
            w_buf[w_idx] <= decrypted_weight;
        w_read_data <= w_buf[w_read_addr];

        if (weight_valid && current_layer == 3'd7)
            b_buf[b_idx] <= decrypted_weight;
    end

    // ---- All control/counter logic: reset lives here instead ----
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            w_idx <= 0; b_idx <= 0;
            w_loaded <= 0; b_loaded <= 0; fc2_weights_ready <= 0;
            prev_layer_track <= 0;
        end else begin
            if (current_layer == 3'd6 && prev_layer_track != 3'd6) begin
                w_idx <= 0;
                w_loaded <= 0;
            end
            if (current_layer == 3'd7 && prev_layer_track != 3'd7) begin
                b_idx <= 0;
                b_loaded <= 0;
            end

            if (weight_valid && current_layer == 3'd6) begin
                if (w_idx == 10'd639) w_loaded <= 1'b1;
                w_idx <= w_idx + 10'd1;
            end

            if (weight_valid && current_layer == 3'd7) begin
                if (b_idx == 4'd9) b_loaded <= 1'b1;
                b_idx <= b_idx + 4'd1;
            end

            fc2_weights_ready <= w_loaded && b_loaded;
            prev_layer_track <= current_layer;
        end
    end

endmodule
`timescale 1ns / 1ps

// fc1_weight_buffer
//
// Passively stores FC1's 51,200 weight bytes (800x64, layer_4) and 64
// INT32 bias values (layer_5) as weight_stream_fsm streams them past - does
// NOT compute anything (that's fc1_compute_engine's job, which starts only
// once this buffer AND pool2_output_buffer both report ready).
//
// Uses the registered-read, no-reset memory pattern from day one (proven
// on conv2_weight_buffer.v: 15,013 LUTs/0 BRAM -> 61 LUTs/2 BRAM). This is
// the LARGEST array in the whole design (51,200 entries, over 10x
// conv2_weight_buffer's 4,608) so applying the fix proactively here avoids
// repeating that exact problem at a much larger scale.
//
// w_read_addr formula: i*64+j (i=0-799 input index, j=0-63 output index) -
// matches the original fc1_controller.v's streaming order exactly (j_ctr
// incremented fastest, wrapping every 64, i_ctr advancing after each wrap).

module fc1_weight_buffer (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [7:0]  decrypted_weight,
    input  wire        weight_valid,
    input  wire [2:0]  current_layer,   // 4 = FC1 weights, 5 = FC1 bias

    input  wire [15:0] w_read_addr,     // 0-51199, formula: i*64+j
    output reg  signed [7:0] w_read_data,

    input  wire [5:0]  b_read_addr,     // 0-63
    output wire signed [31:0] b_read_data,

    output reg           fc1_weights_ready
);

    (* ram_style = "block" *) reg signed [7:0]  w_buf [0:51199];
    reg signed [31:0] b_buf [0:63];

    reg [15:0] w_idx;
    reg [7:0]  b_idx;          // 0-255, byte position within the 256-byte bias region
    reg [31:0] bias_accum;
    reg [3:0]  prev_layer_track;
    reg w_loaded, b_loaded;

    assign b_read_data = b_buf[b_read_addr];

    // ---- Memory write+read process: NO reset here, ever - required for
    // Vivado to infer real Block RAM instead of distributed registers. ----
    always @(posedge clk) begin
        if (weight_valid && current_layer == 3'd4)
            w_buf[w_idx] <= decrypted_weight;
        w_read_data <= w_buf[w_read_addr];

        // Bias assembly (little-endian, 4 bytes per output) - kept in this
        // same no-reset block since it's the natural home for b_buf writes.
        if (weight_valid && current_layer == 3'd5) begin
            case (b_idx[1:0])
                2'd0: bias_accum[7:0]   <= decrypted_weight;
                2'd1: bias_accum[15:8]  <= decrypted_weight;
                2'd2: bias_accum[23:16] <= decrypted_weight;
                2'd3: begin
                    bias_accum[31:24] <= decrypted_weight;
                    b_buf[b_idx[7:2]] <= {decrypted_weight, bias_accum[23:0]};
                end
            endcase
        end
    end

    // ---- All control/counter logic: reset lives here instead ----
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            w_idx <= 0; b_idx <= 0;
            w_loaded <= 0; b_loaded <= 0; fc1_weights_ready <= 0;
            prev_layer_track <= 0;
        end else begin
            if (current_layer == 3'd4 && prev_layer_track != 3'd4) begin
                w_idx <= 0;
                w_loaded <= 0;
            end
            if (current_layer == 3'd5 && prev_layer_track != 3'd5) begin
                b_idx <= 0;
                b_loaded <= 0;
            end

            if (weight_valid && current_layer == 3'd4) begin
                if (w_idx == 16'd51199) w_loaded <= 1'b1;
                w_idx <= w_idx + 16'd1;
            end

            if (weight_valid && current_layer == 3'd5) begin
                if (b_idx == 8'd255) b_loaded <= 1'b1;
                b_idx <= b_idx + 8'd1;
            end

            fc1_weights_ready <= w_loaded && b_loaded;
            prev_layer_track <= current_layer;
        end
    end

endmodule
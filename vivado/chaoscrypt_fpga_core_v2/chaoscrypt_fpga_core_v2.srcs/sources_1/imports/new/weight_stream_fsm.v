`timescale 1ns / 1ps

// weight_stream_fsm.v - UPDATED for the INT32-bias byte layout (Conv1/Conv2/FC1
// biases widened from INT8 to INT32; FC2 bias stays INT8, per Aarya's audit).
// Only the layer-boundary address table and TOTAL_WEIGHTS changed below -
// everything else (fetch/decrypt/output sequencing) is untouched.

module weight_stream_fsm (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,          // pulse to begin streaming from address 0

    // Interface to encrypted BRAM
    output reg  [15:0] bram_addr,
    output reg         bram_ena,
    input  wire [7:0]  bram_douta,

    // Interface to chaotic_gen
    output reg         gen_en,
    input  wire [7:0]  keystream_out,
    input  wire        gen_valid_out,

    // Decrypted weight output (one per completed cycle)
    output reg  [7:0]  decrypted_weight,
    output reg  [15:0] weight_addr,        // address that decrypted_weight actually belongs to
    output reg         weight_valid,       // pulses 1 when decrypted_weight is ready
    output reg  [2:0]  current_layer,      // 0-7, which layer this weight belongs to
    output reg         layer_boundary,     // pulses 1 on the FIRST weight of a new layer
    output reg         all_done            // 1 when all 57,050 weights have been streamed
);

    // UPDATED: total byte count grew by 336 bytes (three biases widened to INT32)
    localparam TOTAL_WEIGHTS = 16'd57050;

    // UPDATED layer start addresses - INT32 bias layout (Conv1/Conv2/FC1
    // biases widened to INT32; FC2 bias unchanged at INT8)
    localparam [15:0] L0_START = 16'd0;
    localparam [15:0] L1_START = 16'd144;
    localparam [15:0] L2_START = 16'd208;
    localparam [15:0] L3_START = 16'd4816;
    localparam [15:0] L4_START = 16'd4944;
    localparam [15:0] L5_START = 16'd56144;
    localparam [15:0] L6_START = 16'd56400;
    localparam [15:0] L7_START = 16'd57040;

    localparam ST_IDLE       = 3'd0;
    localparam ST_FETCH      = 3'd1;
    localparam ST_GEN_WAIT   = 3'd2;
    localparam ST_OUTPUT     = 3'd3;
    localparam ST_DONE       = 3'd4;

    reg [2:0] st;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st               <= ST_IDLE;
            bram_addr        <= 16'd0;
            bram_ena         <= 1'b0;
            gen_en           <= 1'b0;
            decrypted_weight <= 8'd0;
            weight_addr      <= 16'd0;
            weight_valid     <= 1'b0;
            current_layer    <= 3'd0;
            layer_boundary   <= 1'b0;
            all_done         <= 1'b0;
        end else begin
            weight_valid   <= 1'b0;
            layer_boundary <= 1'b0;

            case (st)
                ST_IDLE: begin
                    all_done <= 1'b0;
                    if (start) begin
                        bram_addr     <= 16'd0;
                        bram_ena      <= 1'b1;
                        current_layer <= 3'd0;
                        st            <= ST_FETCH;
                    end
                end

                ST_FETCH: begin
                    gen_en <= 1'b1;
                    st     <= ST_GEN_WAIT;
                end

                ST_GEN_WAIT: begin
                    gen_en <= 1'b0;
                    if (gen_valid_out) begin
                        st <= ST_OUTPUT;
                    end
                    // else stay - chaotic_gen takes multiple cycles (MUL1->MUL2->OUT)
                end

                ST_OUTPUT: begin
                    // Capture everything about THIS byte together, using bram_addr
                    // BEFORE it gets incremented below.
                    decrypted_weight <= bram_douta ^ keystream_out;
                    weight_addr      <= bram_addr;
                    weight_valid     <= 1'b1;

                    // Boundary + layer detection keyed to the SAME un-incremented address
                    case (bram_addr)
                        L1_START: begin layer_boundary <= 1'b1; current_layer <= 3'd1; end
                        L2_START: begin layer_boundary <= 1'b1; current_layer <= 3'd2; end
                        L3_START: begin layer_boundary <= 1'b1; current_layer <= 3'd3; end
                        L4_START: begin layer_boundary <= 1'b1; current_layer <= 3'd4; end
                        L5_START: begin layer_boundary <= 1'b1; current_layer <= 3'd5; end
                        L6_START: begin layer_boundary <= 1'b1; current_layer <= 3'd6; end
                        L7_START: begin layer_boundary <= 1'b1; current_layer <= 3'd7; end
                        default: ; // no boundary, current_layer unchanged
                    endcase

                    if (bram_addr == TOTAL_WEIGHTS - 1) begin
                        st <= ST_DONE;
                    end else begin
                        bram_addr <= bram_addr + 16'd1;
                        st        <= ST_FETCH;
                    end
                end

                ST_DONE: begin
                    bram_ena <= 1'b0;
                    all_done <= 1'b1;
                    st       <= ST_IDLE;
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule
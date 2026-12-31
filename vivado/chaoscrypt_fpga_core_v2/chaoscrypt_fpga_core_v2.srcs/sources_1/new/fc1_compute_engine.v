`timescale 1ns / 1ps

// fc1_compute_engine
//
// Starts ONLY once fc1_weights_ready AND pool2_ready are both true - this
// is the actual fix for the old placeholder-activation problem: weight
// streaming finishes early (~halfway through the 8-layer pass), while real
// Pool2 data only exists after the full image pipeline runs. Waiting on
// both naturally makes this fire at the correct time, unlike the old
// fused fc1_controller.v which reacted to weight bytes alone.
//
// Two-state MAC pattern (ST_MAC_ADDR/ST_MAC_ACC) matches
// conv2_compute_engine.v's style, required because fc1_weight_buffer and
// pool2_output_buffer both use registered (1-cycle-latency) reads.
//
// Applies ReLU (negative -> 0), then requantizes its own raw INT32 accumulator
// to INT8 internally (S_fc1_out,
// M/N exposed as parameters for easy recalibration) before storing each
// output - so FC2 gets a clean INT8 read port, same shape as
// conv2_compute_engine's act_read_data.

module fc1_compute_engine #(
    parameter S_FC1_OUT_M = 1171,    // FC1 acc -> INT8, final (Aarya)
    parameter S_FC1_OUT_N = 20
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire        fc1_weights_ready,
    input  wire        pool2_ready,

    // Reads from fc1_weight_buffer
    output wire [15:0] w_read_addr,
    input  wire signed [7:0] w_read_data,
    output wire [5:0]  b_read_addr,
    input  wire signed [31:0] b_read_data,

    // Reads from pool2_output_buffer
    output wire [9:0]  act_read_addr,
    input  wire signed [7:0] act_read_data,

    // Read port for FC2 to consume FC1's real, requantized INT8 output
    input  wire [5:0]  fc1_out_read_addr,
    output wire signed [7:0] fc1_out_read_data,

    output reg          fc1_result_ready
);

    localparam ST_IDLE       = 3'd0;
    localparam ST_MAC_ADDR   = 3'd1;
    localparam ST_MAC_ACC    = 3'd2;
    localparam ST_BIAS       = 3'd3;
    localparam ST_REQUANT    = 3'd4;
    localparam ST_DONE       = 3'd5;

    reg [2:0] st;
    reg [9:0] i_ctr;   // 0-799
    reg [5:0] j_ctr;   // 0-63

    reg signed [31:0] acc;

    assign w_read_addr   = i_ctr * 64 + j_ctr;
    assign b_read_addr   = j_ctr;
    assign act_read_addr = i_ctr;

    // Internal result storage - real, requantized FC1 output, readable by FC2
    reg signed [7:0] fc1_out [0:63];
    assign fc1_out_read_data = fc1_out[fc1_out_read_addr];

    // Internal requantizer instance
    reg  requant_valid_in;
    reg  signed [31:0] requant_raw_in;
    wire signed [7:0]  requant_data_out;
    wire               requant_valid_out;

    requantize_int8 #(
        .M(S_FC1_OUT_M),
        .N(S_FC1_OUT_N)
    ) u_requant (
        .clk(clk), .rst_n(rst_n),
        .raw_in(requant_raw_in), .valid_in(requant_valid_in),
        .data_out(requant_data_out), .valid_out(requant_valid_out)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= ST_IDLE;
            i_ctr <= 0; j_ctr <= 0; acc <= 0;
            fc1_result_ready <= 1'b0;
            requant_valid_in <= 1'b0;
            requant_raw_in <= 32'd0;
        end else begin
            requant_valid_in <= 1'b0;   // default deassert, single-cycle pulse

            case (st)
                ST_IDLE: begin
                    fc1_result_ready <= 1'b0;
                    if (fc1_weights_ready && pool2_ready) begin
                        i_ctr <= 0; j_ctr <= 0; acc <= 0;
                        st <= ST_MAC_ADDR;
                    end
                end

                // Address is set combinationally above (current i_ctr/j_ctr) -
                // this state just lets one clock edge pass so w_read_data /
                // act_read_data's registered outputs catch up.
                ST_MAC_ADDR: begin
                    st <= ST_MAC_ACC;
                end

                ST_MAC_ACC: begin
                    acc <= acc + (w_read_data * act_read_data);

                    if (i_ctr == 10'd799) begin
                        i_ctr <= 0;
                        st <= ST_BIAS;
                    end else begin
                        i_ctr <= i_ctr + 10'd1;
                        st <= ST_MAC_ADDR;   // go set next address, wait again
                    end
                end

                ST_BIAS: begin
                    // b_read_addr = j_ctr, unchanged - bias buffer is small,
                    // combinational read, no extra wait needed
                    acc <= acc + b_read_data;
                    st  <= ST_REQUANT;
                end

                ST_REQUANT: begin
                    // Pulse the requantizer once with the finished accumulator,
                    // then wait for its 1-cycle-later result.
                    if (!requant_valid_in && !requant_valid_out) begin
                        requant_raw_in   <= acc[31] ? 32'sd0 : acc;   // ReLU: FC1 is followed by ReLU in the model
                        requant_valid_in <= 1'b1;
                    end else if (requant_valid_out) begin
                        fc1_out[j_ctr] <= requant_data_out;

                        if (j_ctr == 6'd63) begin
                            st <= ST_DONE;
                        end else begin
                            j_ctr <= j_ctr + 6'd1;
                            acc   <= 0;
                            st    <= ST_MAC_ADDR;
                        end
                    end
                end

                ST_DONE: begin
                    fc1_result_ready <= 1'b1;
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule
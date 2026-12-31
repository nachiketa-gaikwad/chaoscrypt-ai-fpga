`timescale 1ns / 1ps

// fc2_compute_engine
//
// Starts ONLY once fc2_weights_ready AND fc1_result_ready are both true -
// same fix pattern as fc1_compute_engine. No requantization at the output:
// argmax10 only cares about relative ordering of the 10 scores, which a
// uniform positive scale never changes, so raw INT32 accumulators are fine
// to expose directly - keeps argmax10.v completely untouched.
//
// Exposes acc0-acc9 as ten separate signed[31:0] ports (not an array) to
// exactly match argmax10.v's existing port list - internal computation
// uses an array for convenience, mapped to the ports at the boundary.

module fc2_compute_engine (
    input  wire        clk,
    input  wire        rst_n,

    input  wire        fc2_weights_ready,
    input  wire        fc1_result_ready,

    // Reads from fc2_weight_buffer
    output wire [9:0]  w_read_addr,
    input  wire signed [7:0] w_read_data,
    output wire [3:0]  b_read_addr,
    input  wire signed [7:0] b_read_data,

    // Reads from fc1_compute_engine's real output
    output wire [5:0]  act_read_addr,
    input  wire signed [7:0] act_read_data,

    output wire signed [31:0] acc0, acc1, acc2, acc3, acc4,
    output wire signed [31:0] acc5, acc6, acc7, acc8, acc9,
    output reg   fc2_done
);

    localparam ST_IDLE     = 3'd0;
    localparam ST_MAC_ADDR = 3'd1;
    localparam ST_MAC_ACC  = 3'd2;
    localparam ST_BIAS     = 3'd3;
    localparam ST_STORE    = 3'd4;
    localparam ST_DONE     = 3'd5;

    reg [2:0] st;
    reg [5:0] i_ctr;   // 0-63
    reg [3:0] j_ctr;   // 0-9

    reg signed [31:0] acc;
    reg signed [31:0] acc_arr [0:9];

    assign w_read_addr   = i_ctr * 10 + j_ctr;
    assign b_read_addr   = j_ctr;
    assign act_read_addr = i_ctr;

    assign acc0 = acc_arr[0]; assign acc1 = acc_arr[1]; assign acc2 = acc_arr[2];
    assign acc3 = acc_arr[3]; assign acc4 = acc_arr[4]; assign acc5 = acc_arr[5];
    assign acc6 = acc_arr[6]; assign acc7 = acc_arr[7]; assign acc8 = acc_arr[8];
    assign acc9 = acc_arr[9];

    integer k;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= ST_IDLE;
            i_ctr <= 0; j_ctr <= 0; acc <= 0;
            for (k = 0; k < 10; k = k + 1) acc_arr[k] <= 0;
            fc2_done <= 1'b0;
        end else begin
            fc2_done <= 1'b0;

            case (st)
                ST_IDLE: begin
                    if (fc2_weights_ready && fc1_result_ready) begin
                        i_ctr <= 0; j_ctr <= 0; acc <= 0;
                        st <= ST_MAC_ADDR;
                    end
                end

                ST_MAC_ADDR: begin
                    st <= ST_MAC_ACC;
                end

                ST_MAC_ACC: begin
                    acc <= acc + (w_read_data * act_read_data);

                    if (i_ctr == 6'd63) begin
                        i_ctr <= 0;
                        st <= ST_BIAS;
                    end else begin
                        i_ctr <= i_ctr + 6'd1;
                        st <= ST_MAC_ADDR;
                    end
                end

                ST_BIAS: begin
                    acc <= acc + $signed(b_read_data);
                    st  <= ST_STORE;
                end

                ST_STORE: begin
                    acc_arr[j_ctr] <= acc;

                    if (j_ctr == 4'd9) begin
                        st <= ST_DONE;
                        fc2_done <= 1'b1;
                    end else begin
                        j_ctr <= j_ctr + 4'd1;
                        acc   <= 0;
                        st    <= ST_MAC_ADDR;
                    end
                end

                ST_DONE: begin
                    // holds - fc2_done already pulsed once, in ST_STORE
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule
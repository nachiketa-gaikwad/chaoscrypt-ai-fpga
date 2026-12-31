`timescale 1ns / 1ps

// conv2_compute_engine.v - UPDATED: b_read_data widened from signed [7:0] to
// signed [31:0] to match conv2_weight_buffer.v's new INT32 bias storage.
// Everything else UNCHANGED.

module conv2_compute_engine (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire        conv2_ready,
    input  wire        input_ready,
    output wire [12:0] w_read_addr,
    input  wire signed [7:0] w_read_data,
    output wire [4:0]  b_read_addr,
    input  wire signed [31:0] b_read_data,   // WIDENED: was signed [7:0]
    output wire [11:0] act_read_addr,
    input  wire signed [7:0] act_read_data,
    output reg  signed [31:0] conv_out,
    output reg          conv_valid,
    output reg  [3:0]   out_row,
    output reg  [3:0]   out_col,
    output reg  [4:0]   out_f,
    output reg          conv2_compute_done
);
    localparam ST_IDLE=3'd0, ST_MAC_ADDR=3'd1, ST_MAC_ACC=3'd2, ST_BIAS=3'd3, ST_RELU_OUT=3'd4, ST_DONE=3'd5;
    reg [2:0] st;
    reg [3:0] orow_ctr, ocol_ctr;
    reg [4:0] f_ctr;
    reg [1:0] kh_ctr, kw_ctr;
    reg [4:0] cin_ctr;
    reg signed [31:0] acc;

    assign w_read_addr   = ((kh_ctr*3 + kw_ctr)*16 + cin_ctr)*32 + f_ctr;
    assign act_read_addr = ((orow_ctr+kh_ctr)*13 + (ocol_ctr+kw_ctr))*16 + cin_ctr;
    assign b_read_addr   = f_ctr;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= ST_IDLE;
            orow_ctr<=0; ocol_ctr<=0; f_ctr<=0; kh_ctr<=0; kw_ctr<=0; cin_ctr<=0;
            acc<=0; conv_valid<=0; conv2_compute_done<=0;
            conv_out<=0; out_row<=0; out_col<=0; out_f<=0;
        end else begin
            conv_valid <= 1'b0;
            case (st)
                ST_IDLE: begin
                    conv2_compute_done <= 1'b0;
                    if (start && conv2_ready && input_ready) begin
                        orow_ctr<=0; ocol_ctr<=0; f_ctr<=0;
                        kh_ctr<=0; kw_ctr<=0; cin_ctr<=0; acc<=0;
                        st <= ST_MAC_ADDR;
                    end
                end

                // Address is set (via combinational assigns above, using
                // current counters) - this state just lets one clock edge pass
                // so w_read_data/act_read_data's registered outputs catch up.
                ST_MAC_ADDR: begin
                    st <= ST_MAC_ACC;
                end

                ST_MAC_ACC: begin
                    acc <= acc + (w_read_data * act_read_data);
                    if (cin_ctr == 5'd15) begin
                        cin_ctr <= 0;
                        if (kw_ctr == 2'd2) begin
                            kw_ctr <= 0;
                            if (kh_ctr == 2'd2) begin
                                kh_ctr <= 0; st <= ST_BIAS;
                            end else kh_ctr <= kh_ctr + 2'd1;
                        end else kw_ctr <= kw_ctr + 2'd1;
                    end else cin_ctr <= cin_ctr + 5'd1;

                    if (!(cin_ctr == 5'd15 && kw_ctr == 2'd2 && kh_ctr == 2'd2))
                        st <= ST_MAC_ADDR;   // go set next address, wait again
                end

                ST_BIAS: begin
                    acc <= acc + b_read_data;   // bias still combinational, no wait needed
                    st  <= ST_RELU_OUT;
                end

                ST_RELU_OUT: begin
                    conv_out   <= acc[31] ? 32'sd0 : acc;
                    conv_valid <= 1'b1;
                    out_row <= orow_ctr; out_col <= ocol_ctr; out_f <= f_ctr;
                    if (f_ctr == 5'd31) begin
                        f_ctr <= 0;
                        if (ocol_ctr == 4'd10) begin
                            ocol_ctr <= 0;
                            if (orow_ctr == 4'd10) st <= ST_DONE;
                            else begin orow_ctr <= orow_ctr + 4'd1; acc <= 0; st <= ST_MAC_ADDR; end
                        end else begin ocol_ctr <= ocol_ctr + 4'd1; acc <= 0; st <= ST_MAC_ADDR; end
                    end else begin f_ctr <= f_ctr + 5'd1; acc <= 0; st <= ST_MAC_ADDR; end
                end

                ST_DONE: conv2_compute_done <= 1'b1;
                default: st <= ST_IDLE;
            endcase
        end
    end
endmodule
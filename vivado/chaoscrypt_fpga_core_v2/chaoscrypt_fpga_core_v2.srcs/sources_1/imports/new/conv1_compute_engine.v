`timescale 1ns / 1ps

// conv1_compute_engine.v - UPDATED: b_read_data widened from signed [7:0] to
// signed [31:0] to match conv1_weight_buffer.v's new INT32 bias storage.
// Everything else UNCHANGED - `acc <= acc + b_read_data;` in ST_BIAS already
// works correctly with a 32-bit operand, no other logic changes needed.

module conv1_compute_engine (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,          // pulse once both buffers report ready
    input  wire        conv1_ready,    // from conv1_weight_buffer
    input  wire        image_ready,    // from image_buffer

    // Reads from conv1_weight_buffer
    output wire [7:0]  w_read_addr,
    input  wire signed [7:0] w_read_data,
    output wire [3:0]  b_read_addr,
    input  wire signed [31:0] b_read_data,   // WIDENED: was signed [7:0]

    // Reads from image_buffer
    output wire [9:0]  img_read_addr,
    input  wire signed [7:0] img_read_data,

    // Streamed output, one per (row, col, filter)
    output reg  signed [31:0] conv_out,
    output reg          conv_valid,
    output reg  [4:0]   out_row,   // 0-25
    output reg  [4:0]   out_col,   // 0-25
    output reg  [3:0]   out_f,     // 0-15
    output reg          conv1_compute_done
);

    localparam ST_IDLE     = 3'd0;
    localparam ST_MAC      = 3'd1;
    localparam ST_BIAS     = 3'd2;
    localparam ST_RELU_OUT = 3'd3;
    localparam ST_DONE     = 3'd4;

    reg [2:0] st;

    reg [4:0] orow_ctr, ocol_ctr;   // 0-25
    reg [3:0] f_ctr;                 // 0-15
    reg [1:0] kh_ctr, kw_ctr;        // 0-2

    reg signed [31:0] acc;

    // Address generation - purely combinational, so w_read_data/img_read_data
    // reflect the CURRENT counters with zero extra delay (both buffers use
    // combinational reads, same as verified in their own testbenches).
    assign w_read_addr   = (kh_ctr * 3 + kw_ctr) * 16 + f_ctr;
    assign img_read_addr = (orow_ctr + kh_ctr) * 28 + (ocol_ctr + kw_ctr);
    assign b_read_addr   = f_ctr;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= ST_IDLE;
            orow_ctr <= 0; ocol_ctr <= 0; f_ctr <= 0; kh_ctr <= 0; kw_ctr <= 0;
            acc <= 0; conv_valid <= 0; conv1_compute_done <= 0;
            conv_out <= 0; out_row <= 0; out_col <= 0; out_f <= 0;
        end else begin
            conv_valid <= 1'b0;   // default deassert; only ST_RELU_OUT sets it

            case (st)
                ST_IDLE: begin
                    conv1_compute_done <= 1'b0;
                    if (start && conv1_ready && image_ready) begin
                        orow_ctr <= 0; ocol_ctr <= 0; f_ctr <= 0;
                        kh_ctr <= 0; kw_ctr <= 0; acc <= 0;
                        st <= ST_MAC;
                    end
                end

                ST_MAC: begin
                    // Uses the CURRENT combinational read (matches current
                    // kh_ctr/kw_ctr/f_ctr, before they advance below).
                    acc <= acc + (w_read_data * img_read_data);

                    if (kw_ctr == 2'd2) begin
                        kw_ctr <= 2'd0;
                        if (kh_ctr == 2'd2) begin
                            kh_ctr <= 2'd0;
                            st <= ST_BIAS;
                        end else begin
                            kh_ctr <= kh_ctr + 2'd1;
                        end
                    end else begin
                        kw_ctr <= kw_ctr + 2'd1;
                    end
                end

                ST_BIAS: begin
                    acc <= acc + b_read_data;   // b_read_addr = f_ctr, unchanged
                    st  <= ST_RELU_OUT;
                end

                ST_RELU_OUT: begin
                    // ReLU: negative (sign bit set) -> 0, else pass through
                    conv_out   <= acc[31] ? 32'sd0 : acc;
                    conv_valid <= 1'b1;
                    out_row <= orow_ctr;
                    out_col <= ocol_ctr;
                    out_f   <= f_ctr;

                    if (f_ctr == 4'd15) begin
                        f_ctr <= 4'd0;
                        if (ocol_ctr == 5'd25) begin
                            ocol_ctr <= 5'd0;
                            if (orow_ctr == 5'd25) begin
                                st <= ST_DONE;
                            end else begin
                                orow_ctr <= orow_ctr + 5'd1;
                                acc <= 0;
                                st <= ST_MAC;
                            end
                        end else begin
                            ocol_ctr <= ocol_ctr + 5'd1;
                            acc <= 0;
                            st <= ST_MAC;
                        end
                    end else begin
                        f_ctr <= f_ctr + 4'd1;
                        acc <= 0;
                        st <= ST_MAC;
                    end
                end

                ST_DONE: begin
                    conv1_compute_done <= 1'b1;
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule
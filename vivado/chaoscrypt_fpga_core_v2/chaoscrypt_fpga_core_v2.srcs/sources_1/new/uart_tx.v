`timescale 1ns / 1ps

module uart_tx #(
    parameter CLK_FREQ = 100_000_000,   // Nexys4 onboard clock
    parameter BAUD     = 115200
)(
    input  wire       clk,
    input  wire       rst_n,

    input  wire       tx_start,   // pulse: begin sending tx_data (ignored while tx_busy)
    input  wire [7:0] tx_data,

    output reg        tx,         // serial output line (idles high)
    output reg        tx_busy     // 1 while a byte is being transmitted
);

    localparam CLKS_PER_BIT = CLK_FREQ / BAUD;

    localparam ST_IDLE=2'd0, ST_START=2'd1, ST_DATA=2'd2, ST_STOP=2'd3;
    reg [1:0]  st;
    reg [15:0] clk_count;
    reg [2:0]  bit_index;
    reg [7:0]  tx_shift;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st        <= ST_IDLE;
            clk_count <= 0;
            bit_index <= 0;
            tx_shift  <= 0;
            tx        <= 1'b1;   // idle high
            tx_busy   <= 1'b0;
        end else begin
            case (st)
                ST_IDLE: begin
                    tx        <= 1'b1;
                    tx_busy   <= 1'b0;
                    clk_count <= 0;
                    bit_index <= 0;
                    if (tx_start) begin
                        tx_shift <= tx_data;
                        tx_busy  <= 1'b1;
                        tx       <= 1'b0;      // start bit begins immediately
                        st       <= ST_START;
                    end
                end

                ST_START: begin
                    if (clk_count == CLKS_PER_BIT - 1) begin
                        clk_count <= 0;
                        tx        <= tx_shift[0];   // first data bit (LSB first)
                        st        <= ST_DATA;
                    end else clk_count <= clk_count + 1;
                end

                ST_DATA: begin
                    if (clk_count == CLKS_PER_BIT - 1) begin
                        clk_count <= 0;
                        if (bit_index == 3'd7) begin
                            bit_index <= 0;
                            tx        <= 1'b1;      // stop bit
                            st        <= ST_STOP;
                        end else begin
                            bit_index <= bit_index + 3'd1;
                            tx        <= tx_shift[bit_index + 3'd1];
                        end
                    end else clk_count <= clk_count + 1;
                end

                ST_STOP: begin
                    if (clk_count == CLKS_PER_BIT - 1) begin
                        clk_count <= 0;
                        tx_busy   <= 1'b0;
                        st        <= ST_IDLE;
                    end else clk_count <= clk_count + 1;
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule
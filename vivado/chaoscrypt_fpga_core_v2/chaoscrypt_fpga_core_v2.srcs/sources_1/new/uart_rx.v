`timescale 1ns / 1ps

module uart_rx #(
    parameter CLK_FREQ = 100_000_000,   // Nexys4 onboard clock
    parameter BAUD     = 115200
)(
    input  wire       clk,
    input  wire       rst_n,
    input  wire       rx,           // serial input line (idles high)

    output reg  [7:0] data_out,
    output reg        data_valid    // pulses 1 for one cycle when a byte is received
);

    localparam CLKS_PER_BIT = CLK_FREQ / BAUD;
    localparam HALF_BIT     = CLKS_PER_BIT / 2;

    localparam ST_IDLE=2'd0, ST_START=2'd1, ST_DATA=2'd2, ST_STOP=2'd3;
    reg [1:0]  st;
    reg [15:0] clk_count;
    reg [2:0]  bit_index;
    reg [7:0]  rx_shift;

    // 2-stage synchronizer - standard practice for any external async input
    reg rx_sync1, rx_sync2;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin rx_sync1 <= 1'b1; rx_sync2 <= 1'b1; end
        else begin rx_sync1 <= rx; rx_sync2 <= rx_sync1; end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= ST_IDLE; clk_count <= 0; bit_index <= 0;
            rx_shift <= 0; data_valid <= 0; data_out <= 0;
        end else begin
            data_valid <= 1'b0;
            case (st)
                ST_IDLE: begin
                    clk_count <= 0; bit_index <= 0;
                    if (rx_sync2 == 1'b0)           // falling edge -> possible start bit
                        st <= ST_START;
                end

                ST_START: begin
                    if (clk_count == HALF_BIT - 1) begin
                        clk_count <= 0;
                        if (rx_sync2 == 1'b0)       // confirm still low at mid-bit
                            st <= ST_DATA;
                        else
                            st <= ST_IDLE;           // was a glitch, not a real start bit
                    end else clk_count <= clk_count + 1;
                end

                ST_DATA: begin
                    if (clk_count == CLKS_PER_BIT - 1) begin
                        clk_count <= 0;
                        rx_shift[bit_index] <= rx_sync2;   // LSB first (standard UART)
                        if (bit_index == 3'd7) begin
                            bit_index <= 0;
                            st <= ST_STOP;
                        end else bit_index <= bit_index + 3'd1;
                    end else clk_count <= clk_count + 1;
                end

                ST_STOP: begin
                    if (clk_count == CLKS_PER_BIT - 1) begin
                        clk_count  <= 0;
                        data_out   <= rx_shift;
                        data_valid <= 1'b1;         // byte ready
                        st <= ST_IDLE;
                    end else clk_count <= clk_count + 1;
                end

                default: st <= ST_IDLE;
            endcase
        end
    end

endmodule
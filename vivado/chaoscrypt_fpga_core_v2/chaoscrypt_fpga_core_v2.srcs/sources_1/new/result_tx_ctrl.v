`timescale 1ns / 1ps

// result_tx_ctrl
//
// Watches fc2_controller's fc2_done pulse. The instant it fires, captures
// argmax10's current output (valid the same cycle, since fc2_controller
// holds acc0..acc9 steady once done) and pulses uart_tx to send that single
// byte (0-9, the predicted digit) back to the PC.

module result_tx_ctrl (
    input  wire       clk,
    input  wire       rst_n,

    input  wire        fc2_done,     // pulse from fc2_controller
    input  wire [3:0]  argmax_idx,   // from argmax10, combinational off acc0..acc9

    output reg          tx_start,    // pulse to uart_tx
    output reg  [7:0]   tx_data      // byte to send: raw digit value 0-9
);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            tx_start <= 1'b0;
            tx_data  <= 8'd0;
        end else begin
            tx_start <= 1'b0;   // default deassert - single-cycle pulse

            if (fc2_done) begin
                tx_data  <= {4'b0000, argmax_idx};
                tx_start <= 1'b1;
            end
        end
    end

endmodule
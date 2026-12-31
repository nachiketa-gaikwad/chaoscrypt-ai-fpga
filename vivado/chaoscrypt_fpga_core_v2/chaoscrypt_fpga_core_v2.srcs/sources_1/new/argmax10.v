`timescale 1ns / 1ps

// argmax10
//
// Purely combinational: continuously outputs the index (0-9) of whichever
// of the 10 FC2 accumulators currently holds the largest signed value.
// fc2_controller keeps acc0..acc9 held steady after fc2_done, so this is
// safe to sample the moment fc2_done pulses (see result_tx_ctrl.v).

module argmax10 (
    input  wire signed [31:0] acc0, acc1, acc2, acc3, acc4,
    input  wire signed [31:0] acc5, acc6, acc7, acc8, acc9,
    output reg  [3:0]         argmax_idx   // 0-9, winning digit class
);

    integer i;
    reg signed [31:0] vals [0:9];
    reg signed [31:0] best_val;

    always @* begin
        vals[0] = acc0; vals[1] = acc1; vals[2] = acc2; vals[3] = acc3; vals[4] = acc4;
        vals[5] = acc5; vals[6] = acc6; vals[7] = acc7; vals[8] = acc8; vals[9] = acc9;

        best_val   = vals[0];
        argmax_idx = 4'd0;

        for (i = 1; i < 10; i = i + 1) begin
            if (vals[i] > best_val) begin
                best_val   = vals[i];
                argmax_idx = i[3:0];
            end
        end
    end

endmodule
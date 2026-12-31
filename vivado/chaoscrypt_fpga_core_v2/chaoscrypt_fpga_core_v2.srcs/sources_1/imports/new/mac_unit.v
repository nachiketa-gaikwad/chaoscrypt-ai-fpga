module mac_unit #(
    parameter DATA_WIDTH = 8,     // INT8 weights/activations
    parameter ACC_WIDTH  = 32     // accumulator, avoids overflow
)(
    input  wire                          clk,
    input  wire                          rst_n,          // active-low reset
    input  wire                          en,             // 1 = valid weight+activation this cycle
    input  wire                          clear_acc,      // 1 = reset accumulator (new output channel)
    input  wire signed [DATA_WIDTH-1:0]  weight_in,      // post-decryption, from XOR stage directly
    input  wire signed [DATA_WIDTH-1:0]  activation_in,
    output reg  signed [ACC_WIDTH-1:0]   acc_out,
    output reg                           valid_out       // 1 = acc_out is valid this cycle
);

    reg signed [2*DATA_WIDTH-1:0] mult_reg;
    reg                           mult_valid;

    // Stage 1: multiply (registered product)
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mult_reg   <= 0;
            mult_valid <= 0;
        end else if (en) begin
            mult_reg   <= weight_in * activation_in;
            mult_valid <= 1'b1;
        end else begin
            mult_valid <= 1'b0;
        end
    end

    // Stage 2: accumulate
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            acc_out   <= 0;
            valid_out <= 0;
        end else if (clear_acc) begin
            acc_out   <= 0;
            valid_out <= 0;
        end else if (mult_valid) begin
            acc_out   <= acc_out + mult_reg;
            valid_out <= 1'b1;
        end else begin
            valid_out <= 1'b0;
        end
    end

endmodule
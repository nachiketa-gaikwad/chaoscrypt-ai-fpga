// chaotic_gen.v
// Bit-exact RTL implementation of logistic_gen.py
//
// Algorithm:
//   State:        unsigned 64-bit Q32.32
//   r:            round(3.99 * 2^32) = 0x00000003FD70A3D7
//   step:         x_next = (r * ((x * (2^32 - x)) >> 32)) >> 32
//   keystream:    x_next[63:56]
//
// IMPORTANT:
//   - seed is a 64-bit initial Q32.32 state.
//   - seed is sampled on active-low reset (rst_n == 0).
//   - The state advances ONLY when en is asserted.
//   - en starts one multi-cycle generation operation.
//   - valid_out pulses for one clock when keystream_out is valid.
//   - Do NOT reset between layers/weights. Keep rst_n deasserted so the
//     logistic state continues across the entire model.
//
// The implementation is intentionally multi-cycle. It uses inferred
// 64x64 -> 128-bit multipliers, so it is synthesizable but does not claim
// one-byte-per-clock throughput yet.

module chaotic_gen (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        en,          // pulse to generate next keystream byte
    input  wire [63:0] seed,        // initial Q32.32 state
    output reg  [7:0]  keystream_out,
    output reg         valid_out
);

    // Q32.32 constants.
    localparam [63:0] ONE_Q32 = 64'h0000000100000000; // 1.0 in Q32.32
    localparam [63:0] R_Q32   = 64'h00000003FD70A3D7; // round(3.99 * 2^32)

    // Current logistic-map state.
    reg [63:0] state;

    // First product:
    //   prod1 = state * (1 - state)
    // where (1 - state) is represented in Q32.32.
    reg signed [127:0] prod1;

    // Q32.32 result of the first product.
    reg signed [127:0] x_one_minus_x;

    // Second product:
    //   prod2 = R_Q32 * x_one_minus_x
    reg signed [127:0] prod2;

    localparam [1:0] ST_IDLE = 2'd0;
    localparam [1:0] ST_MUL1 = 2'd1;
    localparam [1:0] ST_MUL2 = 2'd2;
    localparam [1:0] ST_OUT  = 2'd3;

    reg [1:0] st;

    // Temporary combinational value for (1 - x).
    // Use 128-bit signed arithmetic to match Python's arbitrary-precision
    // signed intermediate when (1 - x) becomes negative. The final state is
    // masked to 64 bits, exactly as logistic_gen.py does.
    wire signed [127:0] state_ext = $signed({64'd0, state});
    wire signed [127:0] one_ext   = $signed({64'd0, ONE_Q32});
    wire signed [127:0] one_minus_state = one_ext - state_ext;
    wire signed [127:0] r_ext = $signed({93'd0, R_Q32});

    always @(posedge clk) begin
        if (!rst_n) begin
            state          <= seed;
            prod1          <= 128'd0;
            x_one_minus_x  <= 64'd0;
            prod2          <= 128'd0;
            keystream_out  <= 8'd0;
            valid_out      <= 1'b0;
            st             <= ST_IDLE;
        end else begin
            valid_out <= 1'b0;

            case (st)
                ST_IDLE: begin
                    // Capture a request. The state itself is NOT modified yet.
                    if (en) begin
                        st <= ST_MUL1;
                    end
                end

                ST_MUL1: begin
                    // Python:
                    // xx = (x * x) >> 32
                    // one_minus_x = (1 << 32) - x
                    // x_one_minus_x = (x * one_minus_x) >> 32
                    //
                    // We only need x*(1-x); this gives exactly the same
                    // arithmetic as the Python implementation.
                    // Python: (x * one_minus_x) with arbitrary precision.
                    // 128-bit two's-complement arithmetic is sufficient here:
                    // any discarded multiple of 2^128 vanishes from the final
                    // 64-bit state after the subsequent >>32 operations.
                    prod1 <= state_ext * one_minus_state;
                    st    <= ST_MUL2;
                end

                ST_MUL2: begin
                    // Q32.32 truncate: >> 32.
                    x_one_minus_x <= prod1 >>> 32;

                    // The second multiply uses the freshly computed
                    // x*(1-x), so perform the multiplication from prod1's
                    // shifted result directly here.
                    prod2 <= r_ext * (prod1 >>> 32);
                    st    <= ST_OUT;
                end

                ST_OUT: begin
                    // Q32.32 truncate: >> 32.
                    // New state is prod2[95:32].
                    state         <= prod2[95:32];

                    // Python state_to_byte(): (x >> 56) & 0xFF
                    // x = prod2 >> 32, therefore x[63:56] == prod2[95:88].
                    keystream_out <= prod2[95:88];
                    valid_out     <= 1'b1;
                    st            <= ST_IDLE;
                end

                default: begin
                    st <= ST_IDLE;
                end
            endcase
        end
    end

endmodule

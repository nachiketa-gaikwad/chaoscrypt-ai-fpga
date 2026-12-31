`timescale 1ns / 1ps

// top_module.v
//
// OPTION A - REAL INFERENCE BUILD. Every stage now consumes real data:
// Pool1 -> (S_conv1_out requant) -> Conv2 -> Pool2 -> (S_in requant) ->
// FC1 -> (S_fc1_out requant, done internally in fc1_compute_engine) -> FC2
// -> argmax -> result. No placeholder activations anywhere.
//
// KEY ARCHITECTURAL FIX vs the earlier Option B build: FC1/FC2 are now
// split into a passive weight buffer + a compute engine that waits for
// BOTH real weights AND real upstream data - mirrors the pattern Conv1/
// Conv2 already used. The old fused fc1_controller.v/fc2_controller.v
// reacted to weight bytes alone, which is why they could only ever use a
// placeholder activation (weight streaming finishes long before the real
// image data is ready).
//
// REQUANT MULTIPLIERS are the final M/N pairs from Aarya's validation package
// and are kept as parameters so any future change is a one-line edit below.
//
// FLATTEN ORDER (confirmed by Aarya's package): Pool2's [5,5,32] output is
// flattened row-major, channel fastest - (row*5+col)*32+f - which is exactly
// the order Pool2 streams it out, so pool2_output_buffer just stores it in
// arrival order.
//
// PIXEL INPUT: the PC sends pixels already quantized to INT8 as
// (raw*127+127)//255 (range 0..127) - see host_send_image.py.
//
// BRAM PORT NAMES: confirmed against the real blk_mem_gen_3 instantiation
// template (clka/ena/wea/addra/dina/douta). wea/dina tied off since
// weight_stream_fsm only ever reads.
//
// REKEY (23 Oct 2026): periodic ESP re-key. esp_link_top repeats the key
// handshake every REKEY_SEC seconds (0 = off, the default here; top_board
// sets 60). If a re-key fails or unwraps to a different key, 'lockout' is
// set until reset, and this module then blocks new images (PC bytes no
// longer reach uart_image_bridge), blocks the result byte to the PC, and
// darkens LED0, the result LED and the digit LEDs. The INTERNAL
// model_key_valid is never touched (its rising edge starts weight_stream_fsm,
// section 3). Every changed line is tagged "// REKEY".

module top_module #(
    // Real hardware values by default - a testbench can override these to
    // speed up simulation. Synthesis/real hardware is unaffected as long
    // as these are left at their defaults.
    parameter CLK_FREQ = 100_000_000,
    parameter PC_BAUD  = 115_200,
    parameter ESP_BAUD = 9_600,

    // Requantization multipliers - FINAL values from Aarya's validation
    // package (latest_deployment): q = clip((acc*M + (1<<(N-1))) >> N, 0, 127).
    // If they ever change, change them here only (never inside
    // requantize_int8.v or fc1_compute_engine.v).
    parameter S_CONV1_OUT_M = 4707,    // Conv1 -> Pool1 INT8 (= Conv2 input)
    parameter S_CONV1_OUT_N = 20,
    parameter S_IN_M        = 917,     // Conv2 -> Pool2 INT8 (= FC1 input)
    parameter S_IN_N        = 19,
    parameter S_FC1_OUT_M   = 1171,    // FC1 acc -> INT8 (= FC2 input)
    parameter S_FC1_OUT_N   = 20,

    // REKEY: periodic ESP re-key. 0 = off (default, keeps every existing
    // testbench valid); top_board sets the real value (60 s).
    parameter REKEY_SEC     = 0,       // REKEY
    parameter REKEY_TRIES   = 3        // REKEY
) (
    input  wire clk,          // 100 MHz system clock (Nexys4 onboard)
    input  wire rst_n,        // global active-low async reset (e.g. board button)

    // ---- PC link: image in, result out ----
    input  wire pc_rx,
    output wire pc_tx,

    // ---- ESP link: model-key handshake ----
    input  wire esp_rx,
    output wire esp_tx,

    // ---- Debug/status outputs (cheap, useful for bring-up - e.g. wire to LEDs) ----
    output wire        dbg_model_key_valid,
    output wire        dbg_weights_loaded,     // latched: full weight stream decrypted
    output wire        dbg_image_ready,
    output wire        dbg_pool2_ready,        // real Pool2 data fully buffered
    output wire        dbg_fc1_result_ready,   // real FC1 output fully computed
    output wire        dbg_result_valid,       // latched: result ready, digit on dbg_argmax_digit
    output wire [3:0]  dbg_argmax_digit,
    output wire        dbg_rekey_heartbeat,    // REKEY: toggles after every successful re-key (LED10)
    output wire        dbg_lockout             // REKEY: 1 = locked out until reset (LED11)
);

    // ========================================================================
    // 0. Reset: asserted asynchronously by the board button, RELEASED
    // synchronously to clk (2-flip-flop synchronizer). Without this, a button
    // release at a random instant could free different parts of the design a
    // clock cycle apart. Everything below uses rst_n_s, never rst_n directly.
    // (It also gives a free 2-cycle reset right after the FPGA is configured.)
    // ========================================================================
    reg [1:0] rst_sync;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) rst_sync <= 2'b00;
        else        rst_sync <= {rst_sync[0], 1'b1};
    end
    wire rst_n_s = rst_sync[1];

    // ========================================================================
    // 1. ESP key-unwrap - recovers the real model key at boot
    //    REKEY: and repeats the handshake every REKEY_SEC seconds afterwards
    // ========================================================================
    wire [63:0] model_key;
    wire        model_key_valid;
    wire        rekey_heartbeat;   // REKEY
    wire        lockout;           // REKEY: latched inside model_key_unwrap until reset

    esp_link_top #(
        .CLK_FREQ(CLK_FREQ),
        .BAUD(ESP_BAUD),
        .REKEY_SEC(REKEY_SEC),       // REKEY
        .REKEY_TRIES(REKEY_TRIES)    // REKEY
    ) u_esp_link (
        .clk(clk), .rst_n(rst_n_s),
        .esp_rx(esp_rx), .esp_tx(esp_tx),
        .model_key(model_key), .model_key_valid(model_key_valid),
        .rekey_heartbeat(rekey_heartbeat), .lockout(lockout)   // REKEY
    );

    // REKEY: LED0 goes dark during lockout. The INTERNAL model_key_valid is
    // never touched - its rising edge starts weight_stream_fsm (section 3).
    assign dbg_model_key_valid = model_key_valid & ~lockout;   // REKEY: was model_key_valid
    assign dbg_rekey_heartbeat = rekey_heartbeat;              // REKEY
    assign dbg_lockout         = lockout;                      // REKEY

    // ========================================================================
    // 2. Main chaotic_gen - seeded ONCE with the real model_key, then run
    // continuously across the whole weight stream. Its reset is held low
    // until model_key_valid, then released and NEVER pulsed again.
    // ========================================================================
    reg main_gen_rst_n;
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s)              main_gen_rst_n <= 1'b0;
        else if (model_key_valid) main_gen_rst_n <= 1'b1;
    end

    wire [7:0] main_keystream;
    wire       main_gen_valid;
    wire       main_gen_en;

    chaotic_gen u_main_gen (
        .clk(clk), .rst_n(main_gen_rst_n), .en(main_gen_en),
        .seed(model_key),
        .keystream_out(main_keystream), .valid_out(main_gen_valid)
    );

    // ========================================================================
    // 3. weight_stream_fsm - one-shot pulse on model_key_valid's rising edge.
    // MUST be a pulse: this FSM loops back to ST_IDLE after finishing.
    // ========================================================================
    reg model_key_valid_prev;
    wire weight_stream_start = model_key_valid && !model_key_valid_prev;
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s) model_key_valid_prev <= 1'b0;
        else        model_key_valid_prev <= model_key_valid;
    end

    wire [15:0] bram_addr;
    wire        bram_ena;
    wire [7:0]  bram_douta;

    wire [7:0]  decrypted_weight;
    wire [15:0] weight_addr;
    wire        weight_valid;
    wire [2:0]  current_layer;
    wire        layer_boundary;
    wire        weights_all_done;

    weight_stream_fsm u_wsfsm (
        .clk(clk), .rst_n(rst_n_s), .start(weight_stream_start),
        .bram_addr(bram_addr), .bram_ena(bram_ena), .bram_douta(bram_douta),
        .gen_en(main_gen_en), .keystream_out(main_keystream), .gen_valid_out(main_gen_valid),
        .decrypted_weight(decrypted_weight), .weight_addr(weight_addr), .weight_valid(weight_valid),
        .current_layer(current_layer), .layer_boundary(layer_boundary), .all_done(weights_all_done)
    );


    // ========================================================================
    // 4. Encrypted model BRAM
    // ========================================================================
    blk_mem_gen_3 u_bram (
        .clka(clk),
        .ena(bram_ena),
        .wea(1'b0),
        .addra(bram_addr),
        .dina(8'd0),
        .douta(bram_douta)
    );

    // ========================================================================
    // 5. Conv1 weight buffer + Conv2 weight buffer - unchanged from before
    // ========================================================================
    wire [7:0] c1_w_read_addr;
    wire signed [7:0] c1_w_read_data;
    wire [3:0] c1_b_read_addr;
    wire signed [31:0] c1_b_read_data;
    wire conv1_ready;

    conv1_weight_buffer u_c1wbuf (
        .clk(clk), .rst_n(rst_n_s),
        .decrypted_weight(decrypted_weight), .weight_valid(weight_valid), .current_layer(current_layer),
        .w_read_addr(c1_w_read_addr), .w_read_data(c1_w_read_data),
        .b_read_addr(c1_b_read_addr), .b_read_data(c1_b_read_data),
        .conv1_ready(conv1_ready)
    );

    wire [12:0] c2_w_read_addr;
    wire signed [7:0] c2_w_read_data;
    wire [4:0] c2_b_read_addr;
    wire signed [31:0] c2_b_read_data;
    wire conv2_ready;

    conv2_weight_buffer u_c2wbuf (
        .clk(clk), .rst_n(rst_n_s),
        .decrypted_weight(decrypted_weight), .weight_valid(weight_valid), .current_layer(current_layer),
        .w_read_addr(c2_w_read_addr), .w_read_data(c2_w_read_data),
        .b_read_addr(c2_b_read_addr), .b_read_data(c2_b_read_data),
        .conv2_ready(conv2_ready)
    );

    // ========================================================================
    // 6. FC1 / FC2 weight buffers - passive, same react-to-current_layer
    // pattern as Conv1/Conv2. Compute engines instantiated later (section 11),
    // after the real activation data they depend on is available.
    // ========================================================================
    wire [15:0] fc1_w_read_addr;
    wire signed [7:0] fc1_w_read_data;
    wire [5:0] fc1_b_read_addr;
    wire signed [31:0] fc1_b_read_data;
    wire fc1_weights_ready;

    fc1_weight_buffer u_fc1wbuf (
        .clk(clk), .rst_n(rst_n_s),
        .decrypted_weight(decrypted_weight), .weight_valid(weight_valid), .current_layer(current_layer),
        .w_read_addr(fc1_w_read_addr), .w_read_data(fc1_w_read_data),
        .b_read_addr(fc1_b_read_addr), .b_read_data(fc1_b_read_data),
        .fc1_weights_ready(fc1_weights_ready)
    );

    wire [9:0] fc2_w_read_addr;
    wire signed [7:0] fc2_w_read_data;
    wire [3:0] fc2_b_read_addr;
    wire signed [7:0] fc2_b_read_data;
    wire fc2_weights_ready;

    fc2_weight_buffer u_fc2wbuf (
        .clk(clk), .rst_n(rst_n_s),
        .decrypted_weight(decrypted_weight), .weight_valid(weight_valid), .current_layer(current_layer),
        .w_read_addr(fc2_w_read_addr), .w_read_data(fc2_w_read_data),
        .b_read_addr(fc2_b_read_addr), .b_read_data(fc2_b_read_data),
        .fc2_weights_ready(fc2_weights_ready)
    );

    // ========================================================================
    // 7. PC image link: uart_rx -> uart_image_bridge -> image_buffer
    // ========================================================================
    wire [7:0] pc_rx_byte;
    wire       pc_rx_valid;

    uart_rx #(
        .CLK_FREQ(CLK_FREQ),
        .BAUD(PC_BAUD)
    ) u_pc_rx (
        .clk(clk), .rst_n(rst_n_s), .rx(pc_rx),
        .data_out(pc_rx_byte), .data_valid(pc_rx_valid)
    );

    wire img_start, img_write_en;
    wire [7:0] img_data_in;
    wire image_ready;
    wire frame_done;
    wire [9:0] byte_count_unused;

    uart_image_bridge u_img_bridge (
        .clk(clk), .rst_n(rst_n_s),
        .rx_data(pc_rx_byte), .rx_data_valid(pc_rx_valid & ~lockout),   // REKEY: no new image during lockout
        .img_start(img_start), .write_en(img_write_en), .data_in(img_data_in),
        .image_ready(image_ready),
        .frame_done(frame_done), .byte_count(byte_count_unused)
    );

    assign dbg_image_ready = image_ready;

    wire [9:0] img_read_addr;
    wire signed [7:0] img_read_data;

    image_buffer u_imgbuf (
        .clk(clk), .rst_n(rst_n_s),
        .img_start(img_start), .write_en(img_write_en), .data_in(img_data_in),
        .read_addr(img_read_addr), .read_data(img_read_data),
        .image_ready(image_ready)
    );

    // ========================================================================
    // 8. Conv1 compute + Pool1. start is a safe LEVEL signal.
    // ========================================================================
    wire conv1_start = conv1_ready && image_ready;

    wire signed [31:0] conv1_out;
    wire conv1_valid;
    wire [4:0] conv1_row, conv1_col;
    wire [3:0] conv1_f;
    wire conv1_compute_done;

    conv1_compute_engine u_conv1 (
        .clk(clk), .rst_n(rst_n_s), .start(conv1_start),
        .conv1_ready(conv1_ready), .image_ready(image_ready),
        .w_read_addr(c1_w_read_addr), .w_read_data(c1_w_read_data),
        .b_read_addr(c1_b_read_addr), .b_read_data(c1_b_read_data),
        .img_read_addr(img_read_addr), .img_read_data(img_read_data),
        .conv_out(conv1_out), .conv_valid(conv1_valid),
        .out_row(conv1_row), .out_col(conv1_col), .out_f(conv1_f),
        .conv1_compute_done(conv1_compute_done)
    );

    wire signed [31:0] pool1_out;
    wire pool1_valid;
    wire [3:0] pool1_row, pool1_col, pool1_f;
    wire pool1_done;

    pool1 u_pool1 (
        .clk(clk), .rst_n(rst_n_s),
        .conv_valid(conv1_valid), .conv_out(conv1_out),
        .out_row(conv1_row), .out_col(conv1_col), .out_f(conv1_f),
        .pool_out(pool1_out), .pool_valid(pool1_valid),
        .pool_row(pool1_row), .pool_col(pool1_col), .pool_f(pool1_f),
        .pool1_done(pool1_done)
    );

    // ========================================================================
    // 9. S_conv1_out requantization: Pool1's raw INT32 -> real INT8 for
    // Conv2's input buffer. Replaces the old raw-truncation placeholder.
    // 1-cycle latency, so conv2_input_buffer's write_en/data_in come from
    // the requantizer's OUTPUT, not directly from pool1_valid/pool1_out.
    // ========================================================================
    wire signed [7:0] c2in_data;
    wire c2in_valid;

    requantize_int8 #(
        .M(S_CONV1_OUT_M),
        .N(S_CONV1_OUT_N)
    ) u_requant_conv1_out (
        .clk(clk), .rst_n(rst_n_s),
        .raw_in(pool1_out), .valid_in(pool1_valid),
        .data_out(c2in_data), .valid_out(c2in_valid)
    );

    // Conv2 input buffer - fed from the requantizer above. buf_start pulses
    // once, aligned to conv1_start's rising edge (Pool1's first real output
    // arrives many cycles later, well after the index reset has settled).
    reg conv1_start_prev;
    wire conv2_input_buf_start = conv1_start && !conv1_start_prev;
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s) conv1_start_prev <= 1'b0;
        else        conv1_start_prev <= conv1_start;
    end

    wire [11:0] c2i_read_addr;
    wire signed [7:0] c2i_read_data;
    wire conv2_input_ready;

    conv2_input_buffer u_c2ibuf (
        .clk(clk), .rst_n(rst_n_s),
        .buf_start(conv2_input_buf_start), .write_en(c2in_valid), .data_in(c2in_data),
        .read_addr(c2i_read_addr), .read_data(c2i_read_data),
        .buf_ready(conv2_input_ready)
    );

    // ========================================================================
    // 10. Conv2 compute + Pool2. start is again a safe LEVEL signal.
    // ========================================================================
    wire conv2_start = conv2_ready && conv2_input_ready;

    wire signed [31:0] conv2_out;
    wire conv2_valid;
    wire [3:0] conv2_row, conv2_col;
    wire [4:0] conv2_f;
    wire conv2_compute_done;

    conv2_compute_engine u_conv2 (
        .clk(clk), .rst_n(rst_n_s), .start(conv2_start),
        .conv2_ready(conv2_ready), .input_ready(conv2_input_ready),
        .w_read_addr(c2_w_read_addr), .w_read_data(c2_w_read_data),
        .b_read_addr(c2_b_read_addr), .b_read_data(c2_b_read_data),
        .act_read_addr(c2i_read_addr), .act_read_data(c2i_read_data),
        .conv_out(conv2_out), .conv_valid(conv2_valid),
        .out_row(conv2_row), .out_col(conv2_col), .out_f(conv2_f),
        .conv2_compute_done(conv2_compute_done)
    );

    wire signed [31:0] pool2_out;
    wire pool2_valid;
    wire [2:0] pool2_row, pool2_col;
    wire [4:0] pool2_f;
    wire pool2_done;

    pool2 u_pool2 (
        .clk(clk), .rst_n(rst_n_s),
        .conv_valid(conv2_valid), .conv_out(conv2_out),
        .out_row(conv2_row), .out_col(conv2_col), .out_f(conv2_f),
        .pool_out(pool2_out), .pool_valid(pool2_valid),
        .pool_row(pool2_row), .pool_col(pool2_col), .pool_f(pool2_f),
        .pool2_done(pool2_done)
    );

    // ========================================================================
    // 11. S_in requantization: Pool2's raw INT32 -> real INT8 for FC1's
    // input buffer. Same 1-cycle-latency pattern as section 9.
    // ========================================================================
    wire signed [7:0] pool2buf_data;
    wire pool2buf_valid;

    requantize_int8 #(
        .M(S_IN_M),
        .N(S_IN_N)
    ) u_requant_s_in (
        .clk(clk), .rst_n(rst_n_s),
        .raw_in(pool2_out), .valid_in(pool2_valid),
        .data_out(pool2buf_data), .valid_out(pool2buf_valid)
    );

    // buf_start pulses once, aligned to conv2_start's rising edge - same
    // reasoning as conv2_input_buf_start above.
    reg conv2_start_prev;
    wire pool2_buf_start = conv2_start && !conv2_start_prev;
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s) conv2_start_prev <= 1'b0;
        else        conv2_start_prev <= conv2_start;
    end

    wire [9:0] pool2_read_addr;
    wire signed [7:0] pool2_read_data;
    wire pool2_ready;

    pool2_output_buffer u_pool2buf (
        .clk(clk), .rst_n(rst_n_s),
        .buf_start(pool2_buf_start), .write_en(pool2buf_valid), .data_in(pool2buf_data),
        .read_addr(pool2_read_addr), .read_data(pool2_read_data),
        .buf_ready(pool2_ready)
    );

    assign dbg_pool2_ready = pool2_ready;

    // ========================================================================
    // 12. FC1 compute engine - starts once fc1_weights_ready AND pool2_ready
    // are both true. Requantizes its own output internally (S_fc1_out).
    // ========================================================================
    wire [5:0] fc1_out_read_addr;
    wire signed [7:0] fc1_out_read_data;
    wire fc1_result_ready;

    fc1_compute_engine #(
        .S_FC1_OUT_M(S_FC1_OUT_M),
        .S_FC1_OUT_N(S_FC1_OUT_N)
    ) u_fc1_compute (
        .clk(clk), .rst_n(rst_n_s),
        .fc1_weights_ready(fc1_weights_ready), .pool2_ready(pool2_ready),
        .w_read_addr(fc1_w_read_addr), .w_read_data(fc1_w_read_data),
        .b_read_addr(fc1_b_read_addr), .b_read_data(fc1_b_read_data),
        .act_read_addr(pool2_read_addr), .act_read_data(pool2_read_data),
        .fc1_out_read_addr(fc1_out_read_addr), .fc1_out_read_data(fc1_out_read_data),
        .fc1_result_ready(fc1_result_ready)
    );

    assign dbg_fc1_result_ready = fc1_result_ready;

    // ========================================================================
    // 13. FC2 compute engine - starts once fc2_weights_ready AND
    // fc1_result_ready are both true. No requantization at its output.
    // ========================================================================
    wire signed [31:0] acc0, acc1, acc2, acc3, acc4, acc5, acc6, acc7, acc8, acc9;
    wire fc2_done;

    fc2_compute_engine u_fc2_compute (
        .clk(clk), .rst_n(rst_n_s),
        .fc2_weights_ready(fc2_weights_ready), .fc1_result_ready(fc1_result_ready),
        .w_read_addr(fc2_w_read_addr), .w_read_data(fc2_w_read_data),
        .b_read_addr(fc2_b_read_addr), .b_read_data(fc2_b_read_data),
        .act_read_addr(fc1_out_read_addr), .act_read_data(fc1_out_read_data),
        .acc0(acc0), .acc1(acc1), .acc2(acc2), .acc3(acc3), .acc4(acc4),
        .acc5(acc5), .acc6(acc6), .acc7(acc7), .acc8(acc8), .acc9(acc9),
        .fc2_done(fc2_done)
    );


    // ========================================================================
    // 14. Argmax -> result send. Unchanged from the Option B build - the
    // scale-invariance of argmax means it never needed to know about
    // requantization in the first place.
    // ========================================================================
    wire [3:0] argmax_idx;

    argmax10 u_argmax (
        .acc0(acc0), .acc1(acc1), .acc2(acc2), .acc3(acc3), .acc4(acc4),
        .acc5(acc5), .acc6(acc6), .acc7(acc7), .acc8(acc8), .acc9(acc9),
        .argmax_idx(argmax_idx)
    );

    assign dbg_argmax_digit = lockout ? 4'd0 : argmax_idx;   // REKEY: digit LEDs dark during lockout

    wire result_tx_start;
    wire [7:0] result_tx_data;

    result_tx_ctrl u_result_ctrl (
        .clk(clk), .rst_n(rst_n_s),
        .fc2_done(fc2_done), .argmax_idx(argmax_idx),
        .tx_start(result_tx_start), .tx_data(result_tx_data)
    );

    wire pc_tx_busy_unused;

    uart_tx #(
        .CLK_FREQ(CLK_FREQ),
        .BAUD(PC_BAUD)
    ) u_pc_tx (
        .clk(clk), .rst_n(rst_n_s),
        .tx_start(result_tx_start & ~lockout), .tx_data(result_tx_data),   // REKEY: no result during lockout
        .tx(pc_tx), .tx_busy(pc_tx_busy_unused)
    );

    // ========================================================================
    // 15. Latched status flags for the LEDs. weights_all_done and fc2_done are
    // only a couple of clock cycles long (~20 ns) - invisible on a real LED -
    // so they are held until the next reset.
    // ========================================================================
    reg weights_loaded_seen, result_seen;
    always @(posedge clk or negedge rst_n_s) begin
        if (!rst_n_s) begin
            weights_loaded_seen <= 1'b0;
            result_seen         <= 1'b0;
        end else begin
            if (weights_all_done) weights_loaded_seen <= 1'b1;
            if (fc2_done)         result_seen         <= 1'b1;
        end
    end
    assign dbg_weights_loaded = weights_loaded_seen;
    assign dbg_result_valid   = result_seen & ~lockout;   // REKEY: result LED dark during lockout

endmodule
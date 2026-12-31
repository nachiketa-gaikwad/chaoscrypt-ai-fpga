`timescale 1ns / 1ps

module synth_wrapper (
    input  wire        clk,
    input  wire        rst_n,

    // Control
    input  wire        start,
    input  wire        img_start,
    input  wire        img_write_en,
    input  wire [7:0]  img_data_in,
    input  wire        act_start,
    input  wire        act_write_en,
    input  wire signed [7:0] act_data_in,
    input  wire [63:0] seed,

    // Observable outputs (prevents logic from being optimized away)
    output wire signed [31:0] pool1_out,
    output wire        pool1_valid,
    output wire signed [31:0] pool2_out,
    output wire        pool2_valid,
    output wire signed [31:0] fc1_read_data,
    input  wire [5:0]  fc1_read_addr,
    output wire signed [31:0] fc2_acc0,
    output wire        fc2_done,
    output wire        all_done_o,
    output wire        conv1_compute_done_o,
    output wire        conv2_compute_done_o
);

    // ---- Encrypted weight stream ----
    wire [15:0] bram_addr;
    wire        bram_ena;
    wire [7:0]  bram_douta;
    wire        gen_en;
    wire [7:0]  keystream_out;
    wire        gen_valid_out;
    wire [7:0]  decrypted_weight;
    wire [15:0] weight_addr;
    wire        weight_valid;
    wire [2:0]  current_layer;
    wire        layer_boundary;
    wire        all_done;

    assign all_done_o = all_done;

    blk_mem_gen_3 enc_bram (
        .clka(clk), .ena(bram_ena), .addra(bram_addr), .douta(bram_douta)
    );

    chaotic_gen gen (
        .clk(clk), .rst_n(rst_n), .en(gen_en), .seed(seed),
        .keystream_out(keystream_out), .valid_out(gen_valid_out)
    );

    weight_stream_fsm fsm (
        .clk(clk), .rst_n(rst_n), .start(start),
        .bram_addr(bram_addr), .bram_ena(bram_ena), .bram_douta(bram_douta),
        .gen_en(gen_en), .keystream_out(keystream_out), .gen_valid_out(gen_valid_out),
        .decrypted_weight(decrypted_weight), .weight_addr(weight_addr),
        .weight_valid(weight_valid), .current_layer(current_layer),
        .layer_boundary(layer_boundary), .all_done(all_done)
    );

    // ---- Conv1 path ----
    wire [7:0]  w1_read_addr;
    wire signed [7:0] w1_read_data;
    wire [3:0]  b1_read_addr;
    wire signed [7:0] b1_read_data;
    wire conv1_ready;

    conv1_weight_buffer cbuf1 (
        .clk(clk), .rst_n(rst_n),
        .decrypted_weight(decrypted_weight), .weight_valid(weight_valid),
        .current_layer(current_layer),
        .w_read_addr(w1_read_addr), .w_read_data(w1_read_data),
        .b_read_addr(b1_read_addr), .b_read_data(b1_read_data),
        .conv1_ready(conv1_ready)
    );

    wire [9:0] img_read_addr;
    wire signed [7:0] img_read_data;
    wire image_ready;

    image_buffer ibuf (
        .clk(clk), .rst_n(rst_n),
        .img_start(img_start), .write_en(img_write_en), .data_in(img_data_in),
        .read_addr(img_read_addr), .read_data(img_read_data),
        .image_ready(image_ready)
    );

    wire signed [31:0] conv1_out;
    wire conv1_valid;
    wire [4:0] c1_row, c1_col;
    wire [3:0] c1_f;
    wire conv1_compute_done;

    assign conv1_compute_done_o = conv1_compute_done;

    conv1_compute_engine conv1 (
        .clk(clk), .rst_n(rst_n), .start(start),
        .conv1_ready(conv1_ready), .image_ready(image_ready),
        .w_read_addr(w1_read_addr), .w_read_data(w1_read_data),
        .b_read_addr(b1_read_addr), .b_read_data(b1_read_data),
        .img_read_addr(img_read_addr), .img_read_data(img_read_data),
        .conv_out(conv1_out), .conv_valid(conv1_valid),
        .out_row(c1_row), .out_col(c1_col), .out_f(c1_f),
        .conv1_compute_done(conv1_compute_done)
    );

    wire [3:0] p1_row, p1_col, p1_f;
    wire pool1_done;

    pool1 p1 (
        .clk(clk), .rst_n(rst_n),
        .conv_valid(conv1_valid), .conv_out(conv1_out),
        .out_row(c1_row), .out_col(c1_col), .out_f(c1_f),
        .pool_out(pool1_out), .pool_valid(pool1_valid),
        .pool_row(p1_row), .pool_col(p1_col), .pool_f(p1_f),
        .pool1_done(pool1_done)
    );

    // ---- Conv2 path ----
    wire [12:0] w2_read_addr;
    wire signed [7:0] w2_read_data;
    wire [4:0]  b2_read_addr;
    wire signed [7:0] b2_read_data;
    wire conv2_ready;

    conv2_weight_buffer cbuf2 (
        .clk(clk), .rst_n(rst_n),
        .decrypted_weight(decrypted_weight), .weight_valid(weight_valid),
        .current_layer(current_layer),
        .w_read_addr(w2_read_addr), .w_read_data(w2_read_data),
        .b_read_addr(b2_read_addr), .b_read_data(b2_read_data),
        .conv2_ready(conv2_ready)
    );

    wire [11:0] act_read_addr;
    wire signed [7:0] act_read_data;
    wire input_ready;

    conv2_input_buffer abuf (
        .clk(clk), .rst_n(rst_n),
        .buf_start(act_start), .write_en(act_write_en), .data_in(act_data_in),
        .read_addr(act_read_addr), .read_data(act_read_data),
        .buf_ready(input_ready)
    );

    wire signed [31:0] conv2_out;
    wire conv2_valid;
    wire [3:0] c2_row, c2_col;
    wire [4:0] c2_f;
    wire conv2_compute_done;

    assign conv2_compute_done_o = conv2_compute_done;

    conv2_compute_engine conv2 (
        .clk(clk), .rst_n(rst_n), .start(start),
        .conv2_ready(conv2_ready), .input_ready(input_ready),
        .w_read_addr(w2_read_addr), .w_read_data(w2_read_data),
        .b_read_addr(b2_read_addr), .b_read_data(b2_read_data),
        .act_read_addr(act_read_addr), .act_read_data(act_read_data),
        .conv_out(conv2_out), .conv_valid(conv2_valid),
        .out_row(c2_row), .out_col(c2_col), .out_f(c2_f),
        .conv2_compute_done(conv2_compute_done)
    );

    wire [2:0] p2_row, p2_col;
    wire [4:0] p2_f;
    wire pool2_done;

    pool2 p2 (
        .clk(clk), .rst_n(rst_n),
        .conv_valid(conv2_valid), .conv_out(conv2_out),
        .out_row(c2_row), .out_col(c2_col), .out_f(c2_f),
        .pool_out(pool2_out), .pool_valid(pool2_valid),
        .pool_row(p2_row), .pool_col(p2_col), .pool_f(p2_f),
        .pool2_done(pool2_done)
    );

    // ---- FC path ----
    wire fc1_done;

    fc1_controller fc1 (
        .clk(clk), .rst_n(rst_n),
        .decrypted_weight(decrypted_weight), .weight_valid(weight_valid),
        .current_layer(current_layer),
        .read_addr(fc1_read_addr), .read_data(fc1_read_data),
        .fc1_done(fc1_done)
    );

    wire signed [31:0] a0,a1,a2,a3,a4,a5,a6,a7,a8,a9;
    assign fc2_acc0 = a0 ^ a1 ^ a2 ^ a3 ^ a4 ^ a5 ^ a6 ^ a7 ^ a8 ^ a9;
    // XOR-combine so none of the 10 accumulators get optimized away,
    // while keeping the wrapper's port count small.

    fc2_controller fc2 (
        .clk(clk), .rst_n(rst_n),
        .decrypted_weight(decrypted_weight), .weight_valid(weight_valid),
        .current_layer(current_layer),
        .acc0(a0), .acc1(a1), .acc2(a2), .acc3(a3), .acc4(a4),
        .acc5(a5), .acc6(a6), .acc7(a7), .acc8(a8), .acc9(a9),
        .fc2_done(fc2_done)
    );

endmodule
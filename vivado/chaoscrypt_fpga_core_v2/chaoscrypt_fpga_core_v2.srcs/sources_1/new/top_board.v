`timescale 1ns / 1ps

// top_board.v - board-level wrapper (new synthesis top).
// Board 100 MHz clock -> clk_wiz_sys (MMCM) -> 25 MHz -> top_module.
// Port names are IDENTICAL to top_module, so chaoscrypt_nexys4.xdc pin
// lines need no change. top_module.v itself is not modified; only its
// CLK_FREQ parameter is overridden here, so both UARTs recompute their
// baud dividers for the 25 MHz clock.
// To move to 50 MHz later: re-customize clk_wiz_sys to 50 MHz and change
// SYS_CLK_FREQ below. Nothing else in this file changes.
//
// REKEY (23 Oct 2026): sets REKEY_SEC = 60 for the real board (top_module's
// default is 0 = off) and passes the two new status outputs to LED10/LED11.
// The re-key timer is derived from CLK_FREQ, so it stays correct at 50 MHz.

module top_board (
    input  wire        clk,          // 100 MHz from the board oscillator (E3)
    input  wire        rst_n,        // CPU RESET button, active-low

    input  wire        pc_rx,
    output wire        pc_tx,
    input  wire        esp_rx,
    output wire        esp_tx,

    output wire        dbg_model_key_valid,
    output wire        dbg_weights_loaded,
    output wire        dbg_image_ready,
    output wire        dbg_pool2_ready,
    output wire        dbg_fc1_result_ready,
    output wire        dbg_result_valid,
    output wire [3:0]  dbg_argmax_digit,
    output wire        dbg_rekey_heartbeat,   // REKEY: LED10
    output wire        dbg_lockout            // REKEY: LED11
);

    localparam SYS_CLK_FREQ = 25_000_000;   // must match clk_wiz_sys clk_out1
    localparam REKEY_SEC    = 60;           // REKEY: ESP re-key period in seconds

    wire clk_sys;
    wire locked;

    clk_wiz_sys u_clk_wiz (
        .clk_out1 (clk_sys),
        .locked   (locked),
        .clk_in1  (clk)
    );

    // Hold the whole design in reset until the button is released AND the
    // MMCM reports a stable clock. top_module's own 2-flop synchronizer
    // (rst_sync) still makes the release synchronous to clk_sys.
    wire core_rst_n = rst_n & locked;

    top_module #(
        .CLK_FREQ(SYS_CLK_FREQ),
        .REKEY_SEC(REKEY_SEC)                 // REKEY
    ) u_core (
        .clk(clk_sys), .rst_n(core_rst_n),
        .pc_rx(pc_rx), .pc_tx(pc_tx),
        .esp_rx(esp_rx), .esp_tx(esp_tx),
        .dbg_model_key_valid(dbg_model_key_valid),
        .dbg_weights_loaded(dbg_weights_loaded),
        .dbg_image_ready(dbg_image_ready),
        .dbg_pool2_ready(dbg_pool2_ready),
        .dbg_fc1_result_ready(dbg_fc1_result_ready),
        .dbg_result_valid(dbg_result_valid),
        .dbg_argmax_digit(dbg_argmax_digit),
        .dbg_rekey_heartbeat(dbg_rekey_heartbeat),   // REKEY
        .dbg_lockout(dbg_lockout)                    // REKEY
    );

endmodule
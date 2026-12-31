`timescale 1ns / 1ps

// esp_link_top
//
// Second, independent UART link (separate physical pins from the PC-image
// UART) between the FPGA and the ESP, dedicated to the key handshake
// (protocol v2 - see model_key_unwrap.v). Wraps uart_rx/uart_tx
// (same modules as the PC link) around model_key_unwrap.
//
// esp_rx / esp_tx are generic port names - they are mapped to PMOD pins in
// the XDC constraints file; nothing here depends on that choice.
//
// REKEY (23 Oct 2026): passes REKEY_SEC / REKEY_TRIES down and exposes
// rekey_heartbeat / lockout. REKEY_SEC = 0 (default) = re-key off, identical
// to the old module.

module esp_link_top #(
    parameter CLK_FREQ    = 100_000_000,
    parameter BAUD        = 9600,
    parameter REKEY_SEC   = 0,       // REKEY: seconds between re-keys, 0 = off
    parameter REKEY_TRIES = 3        // REKEY: failed attempts allowed per re-key
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire        esp_rx,    // serial in, from ESP
    output wire        esp_tx,    // serial out, to ESP

    output wire [63:0] model_key,
    output wire         model_key_valid,

    output wire         rekey_heartbeat,   // REKEY
    output wire         lockout            // REKEY
);

    wire [7:0] rx_byte;
    wire       rx_valid;
    wire       tx_start;
    wire [7:0] tx_data;
    wire       tx_busy;

    uart_rx #(.CLK_FREQ(CLK_FREQ), .BAUD(BAUD)) u_esp_rx (
        .clk(clk), .rst_n(rst_n), .rx(esp_rx),
        .data_out(rx_byte), .data_valid(rx_valid)
    );

    uart_tx #(.CLK_FREQ(CLK_FREQ), .BAUD(BAUD)) u_esp_tx (
        .clk(clk), .rst_n(rst_n),
        .tx_start(tx_start), .tx_data(tx_data),
        .tx(esp_tx), .tx_busy(tx_busy)
    );

    // One UART byte = 10 bit-times. Timeouts inside model_key_unwrap are
    // counted in byte-times so they follow the baud rate automatically.
    model_key_unwrap #(
        .BYTE_CLKS((CLK_FREQ / BAUD) * 10),
        .SEC_CLKS(CLK_FREQ),              // REKEY: one second = CLK_FREQ cycles
        .REKEY_SEC(REKEY_SEC),            // REKEY
        .REKEY_TRIES(REKEY_TRIES)         // REKEY
    ) u_unwrap (
        .clk(clk), .rst_n(rst_n),
        .esp_rx_data(rx_byte), .esp_rx_valid(rx_valid),
        .esp_tx_start(tx_start), .esp_tx_data(tx_data), .esp_tx_busy(tx_busy),
        .model_key(model_key), .model_key_valid(model_key_valid),
        .rekey_heartbeat(rekey_heartbeat), .lockout(lockout)    // REKEY
    );

endmodule
## chaoscrypt_nexys4.xdc - constraints for top_module on the Digilent Nexys4 (XC7A100T-1CSG324C)
## Pin numbers are copied from Digilent's Nexys-4-Master.xdc (rev B board).
## Add ONLY this file to the project's constraints set (constrs_1). Do not add the
## master XDC, blk_mem_gen_3_ooc.xdc or dont_touch.xdc - Vivado manages the last two itself.

## ---- Configuration (3.3 V config banks on this board) ----
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]

## ---- 100 MHz system clock ----
set_property -dict { PACKAGE_PIN E3 IOSTANDARD LVCMOS33 } [get_ports clk]
create_clock -name sys_clk_pin -period 10.00 -waveform {0 5} [get_ports clk]

## ---- Reset: CPU RESET push-button (active-low on this board, matches rst_n) ----
set_property -dict { PACKAGE_PIN C12 IOSTANDARD LVCMOS33 } [get_ports rst_n]

## ---- PC link: on-board USB-UART bridge (master-XDC names are from the FPGA's view) ----
## RsRx = data arriving FROM the PC -> pc_rx ; RsTx = data going TO the PC -> pc_tx
set_property -dict { PACKAGE_PIN C4 IOSTANDARD LVCMOS33 } [get_ports pc_rx]
set_property -dict { PACKAGE_PIN D4 IOSTANDARD LVCMOS33 } [get_ports pc_tx]

## ---- ESP link on PMOD JA (3.3 V logic; also connect GND, e.g. JA pin 5) ----
## JA pin 1 = esp_rx : FPGA INPUT, connect to the ESP's TX pin
## JA pin 2 = esp_tx : FPGA OUTPUT, connect to the ESP's RX pin
set_property -dict { PACKAGE_PIN B13 IOSTANDARD LVCMOS33 } [get_ports esp_rx]
set_property -dict { PACKAGE_PIN F14 IOSTANDARD LVCMOS33 } [get_ports esp_tx]

## ---- Debug / status LEDs ----
## led0 key unwrapped   led1 weights decrypted   led2 image received   led3 Pool2 done
## led4 FC1 done        led5 result ready        led6..9 predicted digit (binary, led6 = LSB)
set_property -dict { PACKAGE_PIN T8 IOSTANDARD LVCMOS33 } [get_ports dbg_model_key_valid]
set_property -dict { PACKAGE_PIN V9 IOSTANDARD LVCMOS33 } [get_ports dbg_weights_loaded]
set_property -dict { PACKAGE_PIN R8 IOSTANDARD LVCMOS33 } [get_ports dbg_image_ready]
set_property -dict { PACKAGE_PIN T6 IOSTANDARD LVCMOS33 } [get_ports dbg_pool2_ready]
set_property -dict { PACKAGE_PIN T5 IOSTANDARD LVCMOS33 } [get_ports dbg_fc1_result_ready]
set_property -dict { PACKAGE_PIN T4 IOSTANDARD LVCMOS33 } [get_ports dbg_result_valid]
set_property -dict { PACKAGE_PIN U7 IOSTANDARD LVCMOS33 } [get_ports {dbg_argmax_digit[0]}]
set_property -dict { PACKAGE_PIN U6 IOSTANDARD LVCMOS33 } [get_ports {dbg_argmax_digit[1]}]
set_property -dict { PACKAGE_PIN V4 IOSTANDARD LVCMOS33 } [get_ports {dbg_argmax_digit[2]}]
set_property -dict { PACKAGE_PIN U3 IOSTANDARD LVCMOS33 } [get_ports {dbg_argmax_digit[3]}]
## REKEY (23 Oct 2026): led10 = re-key heartbeat (toggles each successful re-key), led11 = lockout
set_property -dict { PACKAGE_PIN V1 IOSTANDARD LVCMOS33 } [get_ports dbg_rekey_heartbeat]
set_property -dict { PACKAGE_PIN R1 IOSTANDARD LVCMOS33 } [get_ports dbg_lockout]
## ---- Timing exceptions: slow / asynchronous board I/O (inputs are synchronized inside the design) ----
set_false_path -from [get_ports {rst_n pc_rx esp_rx}]
set_false_path -to   [get_ports {pc_tx esp_tx dbg_*}]

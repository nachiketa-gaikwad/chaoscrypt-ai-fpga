# ChaosCrypt-AI

**A CNN accelerator on an FPGA whose model is stored only in encrypted form, and which stops working when its key device is removed.**

Verilog · Xilinx Artix-7 (Nexys 4, XC7A100T) · Vivado 2025.2 · ESP32 · Python

| Result | Value | Evidence |
|---|---|---|
| Accuracy, bit-exact integer model of the RTL | **98.89 %** (9,889 / 10,000 MNIST test images) | [mnist_accuracy.json](results/mnist_accuracy.json) |
| FPGA vs PC model on hardware | **5 / 5** handwritten images match | [host/vectors](host/vectors) |
| Image sent to digit received | **125–126 ms** | [host/vectors](host/vectors) |
| Timing at 25 MHz | **met**: setup slack +10.753 ns, hold slack +0.031 ns, 0 failing endpoints | [timing report](results/vivado_reports/top_board_timing_summary_routed.rpt) |
| Estimated on-chip power | **0.273 W** (Vivado, medium confidence) | [power report](results/vivado_reports/top_board_power_routed.rpt) |

![Nexys 4 board running the design](results/images/nexys4_running.jpg)

## The problem

A trained neural network is valuable, but FPGA accelerators usually keep its weights as plain data in the bitstream and block RAM. Anyone who copies the bitstream gets the model.

ChaosCrypt-AI does two things about this:

1. **The weights are stored encrypted.** All 57,050 model bytes sit in block RAM as ciphertext. Each byte is decrypted as it is loaded into its layer buffer.
2. **The key lives on another device.** An ESP32 holds it and hands it over wrapped with a hardware-generated random number. The FPGA asks again every 60 seconds and locks itself if the answer is missing or wrong.

## Pipeline

```mermaid
flowchart LR
  subgraph ESP32["ESP32 key custodian"]
    N["Diode noise source"] --> VN["Von Neumann debiasing"] --> WR["Wrap model key"]
  end
  subgraph FPGA["Artix-7 FPGA, 25 MHz"]
    UK["Key unwrap + 60 s re-key"] --> KS["Keystream generator"]
    BR["Encrypted weights in BRAM"] --> X(("XOR"))
    KS --> X --> WB["Layer weight buffers"]
    RX["UART image receiver"] --> C1["Conv1 + ReLU"] --> P1["MaxPool"] --> C2["Conv2 + ReLU"] --> P2["MaxPool"] --> F1["FC1 + ReLU"] --> F2["FC2"] --> AM["Argmax"] --> TX["UART result"]
    WB --> C1 & C2 & F1 & F2
    UK -. lockout .-> RX & TX
  end
  PC["PC host"] -->|"784 pixels"| RX
  TX -->|"digit"| PC
  WR <-->|"UART 9600"| UK
```

### What each block does

| Block | What it does | Source |
|---|---|---|
| Noise source and debiasing | Samples a diode-noise comparator on the ESP32 and removes bias, giving a 64-bit random number | [entropy_conditioner.cpp](firmware/Sentinel/entropy_conditioner.cpp) |
| Key wrapping | Encrypts the model key with a keystream seeded by that number | [provisioner.cpp](firmware/Sentinel/provisioner.cpp) |
| Key unwrap and re-key | Runs the checksummed handshake, recovers the key, repeats every 60 s, and latches a lockout on failure | `model_key_unwrap.v` |
| Keystream generator | 64-bit fixed-point logistic-map recurrence (r = 3.99) that produces one byte per weight | `chaotic_gen.v` |
| Weight stream FSM | Reads ciphertext in order, XORs it and routes each byte to the right layer | `weight_stream_fsm.v` |
| Conv1, Conv2 | 3×3 convolutions with 16 and 32 filters, INT8 weights, INT32 accumulators | `conv1_compute_engine.v`, `conv2_compute_engine.v` |
| Pool1, Pool2 | 2×2 max pooling | `pool1.v`, `pool2.v` |
| Requantizer | Scales INT32 results back to INT8 with multiply, round, shift and clip | `requantize_int8.v` |
| FC1, FC2 | Fully connected layers, 800→64→10 | `fc1_compute_engine.v`, `fc2_compute_engine.v` |
| Argmax and UART | Picks the largest score and sends the digit to the PC | `argmax10.v`, `result_tx_ctrl.v` |

The Verilog is under [chaoscrypt_fpga_core_v2.srcs](vivado/chaoscrypt_fpga_core_v2/chaoscrypt_fpga_core_v2.srcs).

## Results

### FPGA implementation

| Resource | Used | Available | Use |
|---|---:|---:|---:|
| Slice LUTs | 20,873 | 63,400 | 32.92 % |
| Slice registers | 35,303 | 126,800 | 27.84 % |
| Block RAM tiles | 34 | 135 | 25.19 % |
| DSP slices | 54 | 240 | 22.50 % |

![Vivado: all timing constraints met](results/images/vivado_timing_met.png)

The first build ran at the board's 100 MHz and failed timing by 9.919 ns. Moving the core to a 25 MHz clock closed timing without changing the verified datapath. Sending the image over UART takes about 68 ms, so the link, not the CNN, is the largest part of the response time.

Rewriting the Conv2 weight buffer so that Vivado maps it to block RAM cut that module from 15,013 LUTs to 61 LUTs plus 2 BRAM tiles.

### Hardware runs

| Image | PC model | FPGA | Round trip |
|---|:---:|:---:|---:|
| my_digit | 4 | 4 | 126 ms |
| my_digit_1 | 1 | 1 | 125 ms |
| my_digit_11 | 1 | 1 | 125 ms |
| my_digit_5 | 5 | 5 | 125 ms |
| my_digit_6 | 6 | 6 | 126 ms |

The report for `my_digit` carries the label 3, which was typed in by mistake; the image shows a 4.

### Security behaviour in simulation

From the [saved XSim log](results/simulation/tb_top_rekey_xsim.log) of `tb_top_rekey.v`, where time is scaled so that re-keys happen far more often than once a minute:

- 133 re-keys completed during one inference, and all 10 output scores stayed exact.
- When the ESP32 went silent mid-inference, the design locked: the result was not sent and new images were ignored.
- After a reset with the ESP32 back, it recovered.

## Run it

**Without hardware** (Python 3, `numpy`, `pillow`):

```bash
cd host
python fpga_infer.py --selfcheck
python fpga_infer.py test_images/my_digit_5.png --no-send
python evaluate_mnist.py path/to/mnist.npz
```

**With hardware:**

1. Program the Nexys 4 with [top_board.bit](results/top_board.bit), or open the project in [vivado/](vivado/chaoscrypt_fpga_core_v2) with Vivado 2025.2.
2. Flash [firmware/Sentinel](firmware/Sentinel) to an ESP32. Connect ESP TX (GPIO17) to JA1, ESP RX (GPIO16) to JA2, and the grounds. The noise comparator goes to GPIO27.
3. In the ESP32 serial monitor, send `KEY 123456789ABCDEF0`.
4. Install `pyserial`, press CPU RESET, then run `python fpga_infer.py test_images/my_digit_5.png --port COMx`.

## Limitations

- **This is a research prototype, not proven cryptography.** The logistic-map keystream is not a vetted cipher. A product should use a standard one such as AES-CTR or ChaCha20.
- The wrapped key and the random number travel over the same UART, so someone recording that link can recover the key.
- The key in this repository is a public demo key. Use a new key and re-encrypt the weights for any real model.
- The 98.89 % figure comes from the bit-exact PC model. The FPGA itself has been compared on five images and the reference digit.
- The FPGA handles one image per reset.

## Repository layout

```text
vivado/     Vivado project: RTL, testbenches, IP settings, constraints, encrypted weights
host/       PC scripts, test images and saved test vectors
firmware/   ESP32 key-custodian firmware
results/    Bitstream, Vivado reports, simulation log, images
```

## Team

Nachiketa Gaikwad, Omkar Gaikwad and Aarya Gaikwad, guided by Medha Wyawahare and Abhay Chopde, Department of E&TC, Vishwakarma Institute of Technology, Pune.

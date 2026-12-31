#!/usr/bin/env python3
"""
host_send_image.py - send ONE image to the FPGA and print the predicted digit.

Wire format (USB-UART, 115200 baud, 8N1, no flow control):
    PC -> FPGA : 0xAA (sync byte), then 784 pixel bytes, row-major 28x28
    FPGA -> PC : ONE byte = predicted digit 0..9

Every pixel byte is quantized exactly as Aarya's integer model expects:
        q = (raw * 127 + 127) // 255        raw 0..255  ->  q 0..127
(the FPGA stores the bytes as signed INT8, so raw 0..255 must NOT be sent as-is).

MNIST convention: bright digit on a dark background. If your image is a dark
digit on a white background, add --invert.

NOTE: the FPGA runs ONE inference per reset. Press the board's reset button
before sending the next image (the ESP key handshake re-runs automatically).

Requires: pip install pyserial pillow numpy

Examples:
    python host_send_image.py --port COM5 --image digit.png
    python host_send_image.py --port COM5 --image digit.png --invert
    python host_send_image.py --port COM5 --selftest test_vectors.npz     # expects digit 7
"""
import argparse
import sys

import numpy as np

SYNC_BYTE = 0xAA
IMG_SIZE = 28
FRAME_BYTES = IMG_SIZE * IMG_SIZE  # 784


def quantize(raw_u8: np.ndarray) -> np.ndarray:
    """0..255 pixel -> 0..127 INT8 value, identical to the model's input quantization."""
    raw = raw_u8.astype(np.int64)
    return ((raw * 127 + 127) // 255).astype(np.uint8)


def load_image_raw(path: str, invert: bool = False) -> np.ndarray:
    from PIL import Image
    img = Image.open(path).convert("L").resize((IMG_SIZE, IMG_SIZE))
    raw = np.array(img, dtype=np.uint8).reshape(-1)
    if invert:
        raw = 255 - raw
    assert raw.size == FRAME_BYTES
    return raw


def send_and_receive(ser, q_bytes: np.ndarray, timeout_s: float = 10.0):
    """Send sync byte + 784 already-quantized bytes, return the digit (or None on timeout)."""
    assert q_bytes.size == FRAME_BYTES and q_bytes.max() <= 127
    ser.timeout = timeout_s
    ser.reset_input_buffer()
    ser.write(bytes([SYNC_BYTE]) + q_bytes.astype(np.uint8).tobytes())
    ser.flush()
    reply = ser.read(1)
    return reply[0] if reply else None


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", required=True, help="e.g. COM5 (Windows) or /dev/ttyUSB0 (Linux)")
    ap.add_argument("--baud", type=int, default=115200, help="must match the FPGA's PC_BAUD (default 115200)")
    ap.add_argument("--timeout", type=float, default=10.0, help="seconds to wait for the result byte")
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--image", help="any image file; converted to 28x28 grayscale and quantized")
    g.add_argument("--selftest", metavar="NPZ", help="Aarya's test_vectors.npz: sends her digit-7 image, checks the reply")
    ap.add_argument("--invert", action="store_true", help="invert pixels (dark digit on white background)")
    args = ap.parse_args()

    import serial
    expected = None
    if args.selftest:
        d = np.load(args.selftest, allow_pickle=True)
        raw = d["raw_img_uint8"].reshape(-1)
        q = d["q_input_int8"].reshape(-1).astype(np.uint8)
        assert np.array_equal(quantize(raw), q), "quantize() does not reproduce Aarya's q_input - do not trust this script"
        expected = int(d["predicted"])
        print(f"self-test image: Aarya's MNIST test[0], expected digit {expected}")
    else:
        q = quantize(load_image_raw(args.image, args.invert))

    with serial.Serial(args.port, args.baud, timeout=args.timeout) as ser:
        digit = send_and_receive(ser, q, args.timeout)

    if digit is None:
        print(f"NO REPLY within {args.timeout:.0f} s - check reset/handshake/ESP link and the COM port")
        sys.exit(1)
    print(f"FPGA says: {digit}")
    if expected is not None:
        ok = (digit == expected)
        print("SELF-TEST PASS" if ok else f"SELF-TEST FAIL (expected {expected})")
        sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()

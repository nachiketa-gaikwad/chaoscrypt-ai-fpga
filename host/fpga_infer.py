#!/usr/bin/env python3
"""
fpga_infer.py - turn any digit image into ChaosCrypt-AI test vectors, send them to the
FPGA, and compare the FPGA's answer with a bit-exact integer copy of the RTL on the PC.

    python fpga_infer.py --selfcheck                         # checks only, nothing is sent
    python fpga_infer.py --send-reference                    # send the known digit-7 image
    python fpga_infer.py test_images\\my_digit.png --label 3  # one image -> vectors -> FPGA
    python fpga_infer.py test_images\\my_digit.png --no-send  # vectors + PC answer only
    python fpga_infer.py --folder test_images                # every image in a folder

For each image
  1. load (any format/size); auto-detect dark-on-light and invert to MNIST style
     (bright digit on black); --invert / --no-invert force it
  2. MNIST framing: crop to the digit, scale into 20x20, centre by centre of mass in 28x28
     (--plain = simple resize instead)
  3. quantize exactly as the FPGA expects: q = (raw*127 + 127) // 255   (0..127)
  4. expected answer on the PC: decrypt model_encrypted.coe with the model key and run the
     same integer pipeline as the RTL
  5. save vectors to vectors\\<image name>\\
  6. ask for CPU RESET, send 0xAA + 784 bytes at 115200 baud, read the digit, compare

Self-checks at every start (the tool stops if one fails):
  * keystream state after 57,050 bytes == 0xEE95828E30D93CA6 (default key)
  * the digit-7 reference (test_vectors.npz) reproduces all 10 known FC2 scores exactly

DEVELOPMENT TOOL: it contains the model key. Keep it on the lab PC.
Reuses host_send_image.py (quantize, UART framing) and provision_reference.py (keystream)
from the same folder; both files are left untouched.
"""
import argparse
import hashlib
import json
import os
import re
import sys
import time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from host_send_image import quantize, send_and_receive   # proven quantizer + UART framing
from provision_reference import step                     # proven Q32.32 logistic-map step

DEFAULT_COE = os.path.join(HERE, "..", "vivado", "chaoscrypt_fpga_core_v2", "chaoscrypt_fpga_core_v2.srcs",
                           "sources_1", "new", "model_encrypted.coe")
DEFAULT_KEY = "123456789ABCDEF0"
DEFAULT_REF = os.path.join(HERE, "test_vectors.npz")
VECTORS_DIR = os.path.join(HERE, "vectors")
IMAGE_EXT = {".png", ".jpg", ".jpeg", ".bmp", ".gif", ".tif", ".tiff", ".webp"}

MODEL_BYTES = 57050
STATE_AFTER_MODEL = 0xEE95828E30D93CA6        # keystream state after 57,050 steps (default key)
REF_SCORES = [-2141, -2167, -1386, 319, -15739, -315, -21208, 21657, -3355, 4345]
REF_DIGIT = 7

# Requant M/N - identical to the top_module.v parameters
S_CONV1_OUT = (4707, 20)
S_IN = (917, 19)
S_FC1_OUT = (1171, 20)

# Byte layout of the decrypted stream - identical to weight_stream_fsm.v
L0, L1, L2, L3, L4, L5, L6, L7, L_END = 0, 144, 208, 4816, 4944, 56144, 56400, 57040, 57050


# ------------------------------------------------------------------ weights from the COE
def load_model(coe_path, key):
    if not os.path.isfile(coe_path):
        sys.exit(f"ERROR: COE not found: {coe_path}   (use --coe <path>)")
    with open(coe_path, "r") as f:
        text = f.read()
    if not re.search(r"memory_initialization_radix\s*=\s*16", text, re.I):
        sys.exit("ERROR: the COE is not radix 16")
    m = re.search(r"memory_initialization_vector\s*=", text, re.I)
    if not m:
        sys.exit("ERROR: the COE has no memory_initialization_vector")
    enc = np.array([int(t, 16) for t in re.findall(r"[0-9A-Fa-f]+", text[m.end():])], dtype=np.uint8)
    if enc.size != MODEL_BYTES:
        sys.exit(f"ERROR: the COE holds {enc.size} bytes, expected {MODEL_BYTES}")

    ks = np.empty(MODEL_BYTES, dtype=np.uint8)
    st = key
    for i in range(MODEL_BYTES):              # same continuous keystream as chaotic_gen.v
        st, ks[i] = step(st)
    if key == int(DEFAULT_KEY, 16):
        if st != STATE_AFTER_MODEL:
            sys.exit(f"ERROR: keystream state {st:016X} != {STATE_AFTER_MODEL:016X}")
        print(f"[check] keystream state after {MODEL_BYTES:,} bytes = {st:016X}  OK")
    else:
        print("[check] non-default key: keystream state check skipped")

    dec = enc ^ ks
    i8 = lambda a, b: dec[a:b].view(np.int8).astype(np.int64)
    i32 = lambda a, b: np.frombuffer(dec[a:b].tobytes(), dtype="<i4").astype(np.int64)
    W = {
        "w0": i8(L0, L1).reshape(3, 3, 16),        # (kh*3+kw)*16+f
        "b1": i32(L1, L2),                          # 16 x INT32 little-endian
        "w2": i8(L2, L3).reshape(3, 3, 16, 32),    # ((kh*3+kw)*16+cin)*32+f
        "b3": i32(L3, L4),                          # 32 x INT32
        "w4": i8(L4, L5).reshape(800, 64),         # i*64+j
        "b5": i32(L5, L6),                          # 64 x INT32
        "w6": i8(L6, L7).reshape(64, 10),          # i*10+j
        "b7": i8(L7, L_END),                        # 10 x INT8
    }
    with open(coe_path, "rb") as f:
        sha = hashlib.sha256(f.read()).hexdigest()
    return W, sha


# ------------------------------------------------------------------ bit-exact RTL pipeline
def wrap32(x):
    """INT32 accumulator wrap-around, exactly like the RTL's signed [31:0] registers."""
    return ((x + (1 << 31)) % (1 << 32)) - (1 << 31)


def requant(x, mn):
    """requantize_int8.v: (x*M + 2^(N-1)) >>> N, saturate to [-128, 127]."""
    M, N = mn
    return np.clip((x * M + (1 << (N - 1))) >> N, -128, 127)


def run_model(q, W):
    img = q.reshape(28, 28).astype(np.int64)
    win1 = np.lib.stride_tricks.sliding_window_view(img, (3, 3))                 # [r,c,kh,kw]
    conv1 = np.maximum(wrap32(np.einsum("rcij,ijf->rcf", win1, W["w0"]) + W["b1"]), 0)
    pool1 = conv1.reshape(13, 2, 13, 2, 16).max(axis=(1, 3))
    p1q = requant(pool1, S_CONV1_OUT)                                             # [13,13,16]
    win2 = np.lib.stride_tricks.sliding_window_view(p1q, (3, 3), axis=(0, 1))    # [r,c,cin,kh,kw]
    conv2 = np.maximum(wrap32(np.einsum("rcnij,ijnf->rcf", win2, W["w2"]) + W["b3"]), 0)
    pool2 = conv2[:10, :10].reshape(5, 2, 5, 2, 32).max(axis=(1, 3))             # row/col 10 dropped
    x = requant(pool2, S_IN).reshape(800)                                         # (row*5+col)*32+f
    h = requant(np.maximum(wrap32(x @ W["w4"] + W["b5"]), 0), S_FC1_OUT)
    scores = wrap32(h @ W["w6"] + W["b7"])
    return int(np.argmax(scores)), [int(s) for s in scores]                      # first max wins


def reference_q(ref_path):
    d = np.load(ref_path, allow_pickle=True)
    q = d["q_input_int8"].reshape(-1).astype(np.uint8)
    if "raw_img_uint8" in d.files and not np.array_equal(quantize(d["raw_img_uint8"].reshape(-1)), q):
        sys.exit("ERROR: quantize() does not reproduce the reference image")
    return q


def check_reference(W, ref_path):
    if not os.path.isfile(ref_path):
        print(f"[check] WARNING: {ref_path} not found - digit-7 reference check skipped")
        return
    digit, scores = run_model(reference_q(ref_path), W)
    if digit != REF_DIGIT or scores != REF_SCORES:
        print(f"  PC scores: {scores}\n  expected : {REF_SCORES}")
        sys.exit("ERROR: the PC model does not match the FPGA reference - do not trust it")
    print(f"[check] digit-7 reference: all 10 FC2 scores exact, digit {digit}  OK")


# ------------------------------------------------------------------ image -> 28x28
def prepare_image(path, invert_mode, plain):
    from PIL import Image
    R = getattr(Image, "Resampling", Image)
    img = Image.open(path)
    if img.mode in ("RGBA", "LA", "P") or "transparency" in img.info:
        img = img.convert("RGBA")                       # transparent background -> white
        img = Image.alpha_composite(Image.new("RGBA", img.size, (255, 255, 255, 255)), img)
    a = np.array(img.convert("L"), dtype=np.float64)

    h, w = a.shape
    b = max(1, int(round(0.05 * min(h, w))))
    border = np.concatenate([a[:b].ravel(), a[-b:].ravel(), a[:, :b].ravel(), a[:, -b:].ravel()])
    invert = (np.median(border) > 127) if invert_mode == "auto" else (invert_mode == "yes")
    if invert:
        a, border = 255.0 - a, 255.0 - border

    if plain:
        out = Image.fromarray(np.clip(a, 0, 255).astype(np.uint8)).resize((28, 28), R.LANCZOS)
        return np.array(out, dtype=np.uint8), invert

    a = np.clip(a - np.median(border), 0, None)         # remove grey background (photos)
    if a.max() <= 0:
        raise ValueError("no digit found (blank after background removal)")
    a *= 255.0 / a.max()
    a[a < 0.10 * 255] = 0                               # suppress faint noise
    rows = np.where(a.max(axis=1) > 0)[0]
    cols = np.where(a.max(axis=0) > 0)[0]
    a = a[rows[0]:rows[-1] + 1, cols[0]:cols[-1] + 1]   # crop to the digit

    hh, ww = a.shape
    s = 20.0 / max(hh, ww)                              # longest side -> 20 px (MNIST)
    nh, nw = max(1, int(round(hh * s))), max(1, int(round(ww * s)))
    small = np.array(Image.fromarray(a.astype(np.uint8)).resize((nw, nh), R.LANCZOS), dtype=np.float64)
    tot = small.sum()
    if tot <= 0:
        raise ValueError("no digit left after scaling")
    ys, xs = np.indices(small.shape)
    cy, cx = (ys * small).sum() / tot, (xs * small).sum() / tot
    top = int(np.clip(round(14 - cy), 0, 28 - nh))      # centre of mass -> (14, 14)
    left = int(np.clip(round(14 - cx), 0, 28 - nw))
    canvas = np.zeros((28, 28))
    canvas[top:top + nh, left:left + nw] = small
    return np.clip(np.round(canvas), 0, 255).astype(np.uint8), invert


def ascii_preview(q):
    ramp = " .:-=+*#%@"
    return "\n".join("    " + "".join(ramp[min(9, int(v) * 10 // 128)] * 2 for v in row)
                     for row in q.reshape(28, 28))


# ------------------------------------------------------------------ outputs
def write_info(out_dir, info, q):
    with open(os.path.join(out_dir, "expected.json"), "w") as f:
        json.dump(info, f, indent=2)
    lines = [
        f"ChaosCrypt-AI test vectors - {info['name']}",
        f"source        : {info['source']}",
        f"created       : {info['created']}",
        f"options       : inverted={info['inverted']}  plain={info['plain']}",
        f"label         : {info['label']}",
        f"PC digit      : {info['pc_digit']}",
        f"FPGA digit    : {info['fpga_digit']}",
        f"match         : {info['match']}",
        f"round trip    : {info['round_trip_ms']} ms",
        "", "FC2 scores (PC):",
    ]
    lines += [f"  digit {d}: {s:8d}" for d, s in enumerate(info["pc_scores"])]
    lines += ["", "28x28 input sent to the FPGA (INT8, 0..127):"]
    lines += ["  " + " ".join(f"{int(v):3d}" for v in row) for row in q.reshape(28, 28)]
    lines += ["", f"COE    : {info['coe']}", f"sha256 : {info['coe_sha256']}"]
    with open(os.path.join(out_dir, "report.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")


def write_outputs(out_dir, info, raw28, q):
    from PIL import Image
    R = getattr(Image, "Resampling", Image)
    os.makedirs(out_dir, exist_ok=True)
    Image.fromarray(raw28).save(os.path.join(out_dir, "input_28x28.png"))
    Image.fromarray(raw28).resize((280, 280), R.NEAREST).save(os.path.join(out_dir, "preview_10x.png"))
    q.astype(np.uint8).tofile(os.path.join(out_dir, "input_784.bin"))
    with open(os.path.join(out_dir, "input_784.hex"), "w") as f:
        f.write("\n".join(f"{int(v):02X}" for v in q) + "\n")
    with open(os.path.join(out_dir, "tb_img_localparam.v"), "w") as f:
        f.write("    localparam [6271:0] IMG = 6272'h" + "".join(f"{int(v):02X}" for v in q) + ";\n")
    write_info(out_dir, info, q)


# ------------------------------------------------------------------ FPGA
def send_to_fpga(q, args):
    """Returns (digit or None, round-trip ms or None, error text or None)."""
    if not args.no_wait:
        input("  Press CPU RESET on the board, wait for LED0 + LED1, then press Enter ... ")
    import serial
    try:
        with serial.Serial(args.port, args.baud, timeout=args.timeout) as ser:
            t0 = time.perf_counter()
            digit = send_and_receive(ser, q, args.timeout)
            ms = round((time.perf_counter() - t0) * 1000)
    except serial.SerialException as e:
        return None, None, f"cannot open {args.port}: {e}"
    if digit is None:
        return None, None, "no reply"
    return digit, ms, None


def print_no_reply(args):
    print(f"  NO REPLY within {args.timeout:.0f} s. Check:")
    print("    - CPU RESET pressed before sending? (one inference per reset; LED5 on = already used)")
    print("    - LED0 + LED1 on? (LED0 off = no ESP handshake yet)")
    print("    - LED11 off? (on = locked out -> CPU RESET)")
    print("    - right COM port? (python -m serial.tools.list_ports -v)")


def process(path, args, W, sha):
    stem = os.path.splitext(os.path.basename(path))[0]
    label = args.label
    if label is None and args.folder:
        m = re.match(r"^(\d)(?:\D|$)", stem)            # "3.png", "3_a.png" -> label 3
        label = int(m.group(1)) if m else None
    print(f"\n=== {os.path.basename(path)} ===")
    try:
        raw28, inverted = prepare_image(path, args.invert_mode, args.plain)
    except Exception as e:
        print(f"  ERROR: {e}")
        return dict(name=stem, label=label, pc=None, fpga=None, ok=False)

    q = quantize(raw28.reshape(-1))
    pc_digit, scores = run_model(q, W)
    out_dir = os.path.join(VECTORS_DIR, stem)
    info = dict(name=stem, source=os.path.abspath(path), created=time.strftime("%Y-%m-%d %H:%M:%S"),
                inverted=bool(inverted), plain=bool(args.plain), label=label,
                pc_digit=pc_digit, pc_scores=scores, fpga_digit=None, match=None,
                round_trip_ms=None, coe=os.path.abspath(args.coe), coe_sha256=sha)
    write_outputs(out_dir, info, raw28, q)

    print(ascii_preview(q))
    print(f"  inverted: {inverted}   vectors: {out_dir}")
    print(f"  PC expected digit: {pc_digit}" +
          ("" if label is None else f"   (label {label}: {'correct' if pc_digit == label else 'model misread the image'})"))
    if args.no_send:
        return dict(name=stem, label=label, pc=pc_digit, fpga=None, ok=True)

    fpga, ms, err = send_to_fpga(q, args)
    if err == "no reply":
        print_no_reply(args)
    elif err:
        print(f"  ERROR: {err}")
    else:
        ok = (fpga == pc_digit)
        print(f"  FPGA says: {fpga}   PC says: {pc_digit}   -> {'MATCH' if ok else 'MISMATCH'}   ({ms} ms)")
        info.update(fpga_digit=fpga, match=ok, round_trip_ms=ms)
        write_info(out_dir, info, q)
        return dict(name=stem, label=label, pc=pc_digit, fpga=fpga, ok=ok)
    return dict(name=stem, label=label, pc=pc_digit, fpga=None, ok=False)


# ------------------------------------------------------------------ main
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("image", nargs="?", help="image file to test")
    ap.add_argument("--folder", help="test every image in this folder")
    ap.add_argument("--selfcheck", action="store_true", help="run the self-checks only")
    ap.add_argument("--send-reference", action="store_true", help="send the digit-7 reference (expects 7)")
    ap.add_argument("--label", type=int, help="the digit you drew (for the report)")
    g = ap.add_mutually_exclusive_group()
    g.add_argument("--invert", dest="invert_mode", action="store_const", const="yes", help="force inversion")
    g.add_argument("--no-invert", dest="invert_mode", action="store_const", const="no", help="never invert")
    ap.set_defaults(invert_mode="auto")
    ap.add_argument("--plain", action="store_true", help="simple resize, no MNIST crop/centring")
    ap.add_argument("--no-send", action="store_true", help="make vectors only, do not talk to the FPGA")
    ap.add_argument("--no-wait", action="store_true", help="do not wait for Enter before sending")
    ap.add_argument("--port", default="COM23")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--timeout", type=float, default=10.0)
    ap.add_argument("--coe", default=DEFAULT_COE)
    ap.add_argument("--key", default=DEFAULT_KEY, help="model key in hex")
    ap.add_argument("--ref", default=DEFAULT_REF, help="digit-7 reference npz")
    args = ap.parse_args()

    if not (args.selfcheck or args.send_reference or args.image or args.folder):
        ap.error("give an image, --folder, --send-reference or --selfcheck")

    W, sha = load_model(args.coe, int(args.key, 16))
    check_reference(W, args.ref)
    if args.selfcheck:
        print("SELF-CHECK PASSED - the PC model matches the FPGA reference")
        return 0

    if args.send_reference:
        q = reference_q(args.ref)
        print("\n=== digit-7 reference (expected 7) ===")
        fpga, ms, err = send_to_fpga(q, args)
        if err == "no reply":
            print_no_reply(args)
            return 1
        if err:
            print(f"  ERROR: {err}")
            return 1
        print(f"  FPGA says: {fpga}   -> {'MATCH' if fpga == REF_DIGIT else 'MISMATCH'}   ({ms} ms)")
        return 0 if fpga == REF_DIGIT else 1

    if args.image:
        if not os.path.isfile(args.image):
            sys.exit(f"ERROR: image not found: {args.image}")
        return 0 if process(args.image, args, W, sha)["ok"] else 1

    files = sorted(f for f in os.listdir(args.folder) if os.path.splitext(f)[1].lower() in IMAGE_EXT)
    if not files:
        sys.exit(f"ERROR: no images in {args.folder}")
    results = [process(os.path.join(args.folder, f), args, W, sha) for f in files]
    print("\n=== summary ===")
    print(f"  {'image':24s} {'label':>5s} {'PC':>3s} {'FPGA':>4s}  result")
    for r in results:
        res = "OK" if r["ok"] and r["fpga"] is not None else ("vectors only" if r["ok"] else "FAIL")
        print(f"  {r['name'][:24]:24s} {str(r['label']):>5s} {str(r['pc']):>3s} {str(r['fpga']):>4s}  {res}")
    return 0 if all(r["ok"] for r in results) else 1


if __name__ == "__main__":
    sys.exit(main())
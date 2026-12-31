"""
generate_test_vectors.py  (v5 -- interactive)

DEFAULT (no arguments):
    Opens a file picker dialog -- select your image, answer 2 quick questions.
    Falls back to typing the path if the dialog is not available.

        python scripts\\generate_test_vectors.py

BATCH (all images in test_images\\ at once):
    python scripts\\generate_test_vectors.py --batch

SINGLE IMAGE (command-line, no prompts):
    python scripts\\generate_test_vectors.py --image path\\to\\digit.png
    python scripts\\generate_test_vectors.py --image path\\to\\digit.png --label 3

MNIST TEST SET:
    python scripts\\generate_test_vectors.py --mnist 0

OPTIONS:
    --invert    Light digit on dark background (inverts pixels)
    --out DIR   Custom output directory
    --label N   True digit label (for correctness check)
    --batch     Process all images in test_images\\

IMAGE CONSTRAINTS:
    Format     : PNG, JPG, BMP, TIFF, WebP  (any format PIL reads)
    Size       : Any  (auto-resized to 28x28 with LANCZOS)
    Colour     : Any  (auto-converted to grayscale)
    Background : Dark digit on light background (MNIST style)
                 Use --invert or answer Y to the prompt if reversed
    Content    : One digit, centred, filling most of the frame
"""

import os, sys, argparse
import numpy as np

# ============================================================
# Constants
# ============================================================
BASE_DIR        = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN_DIR         = os.path.join(BASE_DIR, "binary_weights")
TEST_IMAGES_DIR = os.path.join(BASE_DIR, "test_images")
SUPPORTED_EXT   = {".png", ".jpg", ".jpeg", ".bmp", ".tiff", ".tif", ".webp"}

M_C1,  N_C1  = 4707, 20
M_C2,  N_C2  = 917,  19
M_FC1, N_FC1 = 1171, 20

# ============================================================
# CLI
# ============================================================
parser = argparse.ArgumentParser(
    description="Generate FPGA integer test vectors. Run with NO arguments for interactive mode.",
    formatter_class=argparse.RawDescriptionHelpFormatter
)
src = parser.add_mutually_exclusive_group()
src.add_argument("--image",  metavar="PATH",  help="Path to a single digit image.")
src.add_argument("--mnist",  metavar="INDEX", type=int, help="MNIST test set index (0-9999).")
src.add_argument("--batch",  action="store_true", help="Process all images in test_images\\.")
parser.add_argument("--invert", action="store_true", help="Invert pixels.")
parser.add_argument("--out",    metavar="DIR",  help="Custom output directory.")
parser.add_argument("--label",  metavar="DIGIT", type=int, default=None)
args = parser.parse_args()

# ============================================================
# Pillow
# ============================================================
try:
    from PIL import Image as PILImage
except ImportError:
    sys.exit("ERROR: Pillow is required.  Run: pip install Pillow")

# ============================================================
# Interactive helpers
# ============================================================
def pick_file_dialog():
    """Open a GUI file picker. Returns path string or None."""
    try:
        import tkinter as tk
        from tkinter import filedialog
        root = tk.Tk()
        root.withdraw()
        root.lift()
        root.attributes("-topmost", True)
        path = filedialog.askopenfilename(
            title="Select digit image",
            filetypes=[
                ("Image files", "*.png *.jpg *.jpeg *.bmp *.tiff *.tif *.webp"),
                ("All files", "*.*"),
            ]
        )
        root.destroy()
        return path or None
    except Exception:
        return None

def ask_label():
    """Prompt for true label. Returns int or None."""
    try:
        raw = input("  True label (0-9), or press Enter to skip: ").strip()
        if raw == "":
            return None
        v = int(raw)
        return v if 0 <= v <= 9 else None
    except (ValueError, EOFError):
        return None

def ask_invert():
    """Ask if image background is dark (needs inversion)."""
    try:
        raw = input("  Light digit on DARK background? (y/N): ").strip().lower()
        return raw in ("y", "yes")
    except EOFError:
        return False

# ============================================================
# Build the list of images to process
# Each entry: (raw_hw, true_label|None, source_name, out_dir, invert)
# ============================================================
batch = []

if not args.batch and args.image is None and args.mnist is None:
    # ── INTERACTIVE MODE ───────────────────────────────────
    print()
    print("=" * 52)
    print("  FPGA Test Vector Generator")
    print("=" * 52)
    print()

    print("Opening file picker...")
    img_path = pick_file_dialog()

    if img_path:
        print(f"  Selected : {img_path}")
    else:
        print("  (No file picker available -- type path below)")
        try:
            img_path = input("  Image path: ").strip().strip('"').strip("'")
        except EOFError:
            img_path = ""

    print()

    if not img_path or not os.path.isfile(img_path):
        sys.exit("ERROR: No valid image provided.")

    true_label = ask_label()
    invert     = ask_invert()
    print()

    stem    = os.path.splitext(os.path.basename(img_path))[0]
    img     = PILImage.open(img_path).convert("L").resize((28, 28), PILImage.LANCZOS)
    raw_hw  = np.array(img, dtype=np.uint8)
    if invert:
        raw_hw = 255 - raw_hw
    out_dir = args.out or os.path.join(BASE_DIR, "deployment", f"test_vectors_{stem}")
    batch.append((raw_hw, true_label, stem, out_dir))

elif args.batch:
    # ── BATCH MODE ────────────────────────────────────────
    if not os.path.isdir(TEST_IMAGES_DIR):
        sys.exit(f"ERROR: test_images\\ not found at {TEST_IMAGES_DIR}")
    found = sorted(
        f for f in os.listdir(TEST_IMAGES_DIR)
        if os.path.splitext(f)[1].lower() in SUPPORTED_EXT
    )
    if not found:
        print(f"No images found in {TEST_IMAGES_DIR}")
        sys.exit(0)
    print(f"Batch mode -- {len(found)} image(s) found")
    print()
    for fname in found:
        stem    = os.path.splitext(fname)[0]
        img     = PILImage.open(os.path.join(TEST_IMAGES_DIR, fname)).convert("L").resize((28, 28), PILImage.LANCZOS)
        raw_hw  = np.array(img, dtype=np.uint8)
        out_dir = os.path.join(BASE_DIR, "deployment", f"test_vectors_{stem}")
        batch.append((raw_hw, None, stem, out_dir))

elif args.mnist is not None:
    # ── MNIST MODE ────────────────────────────────────────
    import tensorflow as tf
    (_, _), (x_test, y_test) = tf.keras.datasets.mnist.load_data()
    idx = args.mnist
    if not (0 <= idx < len(x_test)):
        sys.exit(f"ERROR: Index must be 0-{len(x_test)-1}")
    raw_hw      = x_test[idx]
    true_label  = int(y_test[idx]) if args.label is None else args.label
    source_name = f"mnist_test_{idx}"
    if args.invert:
        raw_hw = 255 - raw_hw
    out_dir = args.out or os.path.join(BASE_DIR, "deployment", f"test_vectors_{source_name}")
    batch.append((raw_hw, true_label, source_name, out_dir))

else:
    # ── SINGLE FILE MODE (--image) ────────────────────────
    if not os.path.isfile(args.image):
        sys.exit(f"ERROR: File not found: {args.image}")
    stem    = os.path.splitext(os.path.basename(args.image))[0]
    img     = PILImage.open(args.image).convert("L").resize((28, 28), PILImage.LANCZOS)
    raw_hw  = np.array(img, dtype=np.uint8)
    if args.invert:
        raw_hw = 255 - raw_hw
    out_dir = args.out or os.path.join(BASE_DIR, "deployment", f"test_vectors_{stem}")
    batch.append((raw_hw, args.label, stem, out_dir))

# ============================================================
# Load weights once (reused for every image in batch)
# ============================================================
def load_bin(name, dtype):
    return np.frombuffer(
        open(os.path.join(BIN_DIR, f"{name}.bin"), "rb").read(), dtype=dtype
    )

w0 = load_bin("layer_0", np.int8);   b1 = load_bin("layer_1", np.int32)
w2 = load_bin("layer_2", np.int8);   b3 = load_bin("layer_3", np.int32)
w4 = load_bin("layer_4", np.int8);   b5 = load_bin("layer_5", np.int32)
w6 = load_bin("layer_6", np.int8);   b7 = load_bin("layer_7", np.int8)

w0_flat = w0.reshape(9,   16).astype(np.int32)
w2_flat = w2.reshape(144, 32).astype(np.int32)
w4_2d   = w4.reshape(800, 64).astype(np.int32)
w6_2d   = w6.reshape(64,  10).astype(np.int32)

# ============================================================
# Pipeline helpers
# ============================================================
def requant(arr, M, N):
    return np.clip(
        (arr.astype(np.int64) * M + (1 << (N - 1))) >> N, 0, 127
    ).astype(np.int32)

def maxpool2x2(x):
    h, w, c = x.shape
    H, W = (h // 2) * 2, (w // 2) * 2
    return x[:H, :W, :].reshape(h//2, 2, w//2, 2, c).max(axis=(1, 3))

def run_pipeline(raw_hw):
    q_input = np.clip(
        np.rint(raw_hw.astype(np.float32) * 127.0 / 255.0), 0, 127
    ).astype(np.uint8)

    # Conv1
    patches1   = np.lib.stride_tricks.sliding_window_view(
                     q_input.astype(np.int32), (3, 3)).reshape(26, 26, 9)
    conv1_acc  = np.einsum('yxk,kf->yxf', patches1, w0_flat, dtype=np.int64).astype(np.int32) + b1
    conv1_relu = np.maximum(0, conv1_acc)
    q_pool1    = maxpool2x2(requant(conv1_relu, M_C1, N_C1)).astype(np.int32)

    # Conv2
    patches2   = np.lib.stride_tricks.sliding_window_view(
                     q_pool1.astype(np.int32), (3, 3, 16))[:, :, 0].reshape(11, 11, 144)
    conv2_acc  = np.einsum('yxk,kf->yxf', patches2, w2_flat, dtype=np.int64).astype(np.int32) + b3
    conv2_relu = np.maximum(0, conv2_acc)
    q_flat     = maxpool2x2(requant(conv2_relu, M_C2, N_C2)).astype(np.int32).flatten(order='C')

    # FC1
    fc1_acc  = q_flat.astype(np.int32) @ w4_2d + b5
    fc1_relu = np.maximum(0, fc1_acc)
    q_fc1    = requant(fc1_relu, M_FC1, N_FC1)

    # FC2
    fc2_acc   = q_fc1.astype(np.int32) @ w6_2d + b7.astype(np.int32)
    predicted = int(np.argmax(fc2_acc))

    return dict(
        q_input=q_input,
        conv1_acc=conv1_acc, q_pool1=q_pool1,
        conv2_acc=conv2_acc, q_flat=q_flat,
        fc1_acc=fc1_acc, q_fc1=q_fc1,
        fc2_acc=fc2_acc, predicted=predicted,
    )

def write_report(r, raw_hw, true_label, source_name, out_dir):
    lines = []
    def log(*a): lines.append(" ".join(str(x) for x in a))

    q_input = r['q_input']
    q_flat  = r['q_flat']
    q_pool1 = r['q_pool1']

    log("=" * 66)
    log(f"FPGA VALIDATION TEST VECTORS  |  {source_name}")
    log(f"Label  : {true_label if true_label is not None else '(not provided)'}")
    log("=" * 66)

    log(); log("-" * 66); log("STEP 1 -- INPUT IMAGE (784 bytes)")
    log(f"Rule       : q = clip( round(raw * 127.0 / 255.0), 0, 127 )")
    log(f"Raw range  : [{raw_hw.min()}, {raw_hw.max()}]")
    log(f"INT8 range : [{q_input.min()}, {q_input.max()}]  Non-zero: {int(np.sum(q_input>0))}/784")
    log()
    log("28x28 quantized image:")
    for row in range(28):
        log("  " + " ".join(f"{int(q_input[row,c]):3d}" for c in range(28)))
    log()
    log("784-byte hex dump (28 bytes per row):")
    for row in range(28):
        log("  " + " ".join(f"{int(v):02x}" for v in q_input.flatten()[row*28:(row+1)*28]))

    log(); log("-" * 66); log("STEP 2 -- CONV1 -> POOL1 (13x13x16)")
    log(f"Conv1 acc32 range : [{r['conv1_acc'].min()}, {r['conv1_acc'].max()}]")
    log(f"Pool1 range       : [{q_pool1.min()}, {q_pool1.max()}]  Non-zero: {int(np.sum(q_pool1>0))}/{13*13*16}")
    log()
    log("Pool1 -- channel 0, 13x13:")
    for row in range(13):
        log("  " + " ".join(f"{int(q_pool1[row,c,0]):3d}" for c in range(13)))
    log()
    log("Pool1 -- all 16 channels at [6,6]:")
    log("  " + " ".join(f"{int(q_pool1[6,6,c]):3d}" for c in range(16)))
    log()
    log("Pool1 full 13x13x16 (hex, 16 channels per position):")
    for y in range(13):
        for x in range(13):
            log(f"  [{y:2d},{x:2d}]: " + " ".join(f"{int(q_pool1[y,x,c]):02x}" for c in range(16)))

    log(); log("-" * 66); log("STEP 3 -- CONV2 -> POOL2 -> FLATTEN (800)")
    log(f"Conv2 acc32 range : [{r['conv2_acc'].min()}, {r['conv2_acc'].max()}]")
    log(f"q_flat range      : [{q_flat.min()}, {q_flat.max()}]  Non-zero: {int(np.sum(q_flat>0))}/800")
    log()
    log("Full 800-vector (hex, 32 per row = 1 spatial position):")
    for i in range(25):
        log(f"  [{i:2d}]: " + " ".join(f"{int(v):02x}" for v in q_flat[i*32:(i+1)*32]))

    log(); log("-" * 66); log("STEP 4 -- FC1 -> REQUANT (64)")
    log(f"FC1 acc32 range : [{r['fc1_acc'].min()}, {r['fc1_acc'].max()}]")
    log()
    log("FC1 raw -- 64 values:")
    for i in range(0, 64, 8):
        log("  " + " ".join(f"{int(r['fc1_acc'][j]):10d}" for j in range(i, min(i+8,64))))
    log()
    log("FC1 after requant -- 64 INT8:")
    log("  " + " ".join(f"{int(v):3d}" for v in r['q_fc1']))
    log(f"  Range: [{r['q_fc1'].min()}, {r['q_fc1'].max()}]  Non-zero: {int(np.sum(r['q_fc1']>0))}/64")

    log(); log("-" * 66); log("STEP 5 -- FC2 SCORES + PREDICTION")
    log("digit: " + "  ".join(f"{d:6d}" for d in range(10)))
    log("score: " + "  ".join(f"{int(v):6d}" for v in r['fc2_acc']))
    log()
    log(f"Predicted : {r['predicted']}")
    if true_label is not None:
        log(f"True label: {true_label}")
        log(f"Correct   : {'YES' if r['predicted'] == true_label else 'NO'}")
    log()
    log("INT32 hex (little-endian, 4 bytes each):")
    for k in range(10):
        v = int(r['fc2_acc'][k]) & 0xFFFFFFFF
        log(f"  digit {k}: {int(r['fc2_acc'][k]):10d}  |  "
            f"{v&0xFF:02x} {(v>>8)&0xFF:02x} {(v>>16)&0xFF:02x} {(v>>24)&0xFF:02x}")

    log(); log("=" * 66); log("REQUANTIZATION FORMULAS")
    log("q = clip( (acc32*M + (1<<(N-1))) >> N,  0,  127 )  -- round-half-up")
    log("  Pixel->INT8      : q = clip( (raw*127+127)/255,  0, 127 )")
    log("  Conv1->Pool1 INT8:  M=4707  N=20  error=0.0081%")
    log("  Conv2->Pool2 INT8:  M=917   N=19  error=0.0212%")
    log("  FC1->INT8        :  M=1171  N=20  error=0.0027%")

    with open(os.path.join(out_dir, "test_vectors.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(lines))

    np.savez(
        os.path.join(out_dir, "test_vectors.npz"),
        source_name=source_name, predicted=r['predicted'],
        true_label=true_label if true_label is not None else -1,
        raw_img_uint8=raw_hw,   q_input_int8=q_input,
        q_pool1_int8=q_pool1.astype(np.uint8),
        q_flat_int8=q_flat.astype(np.uint8),
        fc1_acc_int32=r['fc1_acc'].astype(np.int32),
        q_fc1_int8=r['q_fc1'].astype(np.uint8),
        fc2_acc_int32=r['fc2_acc'].astype(np.int32),
        M_C1=M_C1, N_C1=N_C1, M_C2=M_C2, N_C2=N_C2, M_FC1=M_FC1, N_FC1=N_FC1,
    )

# ============================================================
# Process all images
# ============================================================
summary = []

for i, entry in enumerate(batch):
    raw_hw, true_label, source_name, out_dir = entry

    if len(batch) > 1:
        print(f"[{i+1}/{len(batch)}] {source_name} ...", end=" ", flush=True)

    os.makedirs(out_dir, exist_ok=True)
    PILImage.fromarray(raw_hw).save(os.path.join(out_dir, "input_image.png"))

    r = run_pipeline(raw_hw)
    write_report(r, raw_hw, true_label, source_name, out_dir)

    pred    = r['predicted']
    correct = None if true_label is None else (pred == true_label)

    if len(batch) > 1:
        status = "YES" if correct else ("NO" if correct is False else "?")
        print(f"predicted={pred}  correct={status}")
    else:
        print(f"Predicted : {pred}")
        if true_label is not None:
            print(f"Correct   : {'YES' if correct else 'NO'}")
        print(f"Output    : {out_dir}")

    summary.append((source_name, pred, true_label, correct))

# ============================================================
# Batch summary
# ============================================================
if len(batch) > 1:
    labelled = [(n, p, t, c) for n, p, t, c in summary if t is not None]
    print()
    print("=" * 52)
    print(f"  Processed : {len(batch)} images")
    if labelled:
        ok = sum(1 for *_, c in labelled if c)
        print(f"  Correct   : {ok} / {len(labelled)}")
    print(f"  Output    : deployment\\test_vectors_<name>\\")
    print("=" * 52)

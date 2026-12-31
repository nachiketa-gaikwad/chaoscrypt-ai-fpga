"""Accuracy of the bit-exact integer model of the RTL on the 10,000-image MNIST test set (no FPGA needed).

    python evaluate_mnist.py path/to/mnist.npz        # Keras-format MNIST file

It decrypts model_encrypted.coe and runs the integer pipeline of fpga_infer.py in 4 processes.
"""
import json, os, sys
from multiprocessing import Pool
import numpy as np
import fpga_infer as f

HERE = os.path.dirname(os.path.abspath(__file__))

def part(a):
    path, lo, hi = a
    W, _ = f.load_model(f.DEFAULT_COE, int(f.DEFAULT_KEY, 16))
    f.check_reference(W, f.DEFAULT_REF)
    d = np.load(path); cm = np.zeros((10, 10), int)
    for x, t in zip(d["x_test"][lo:hi], d["y_test"][lo:hi]):
        cm[t, f.run_model(f.quantize(x.reshape(-1)), W)[0]] += 1
    return cm

if __name__ == "__main__":
    if len(sys.argv) != 2: sys.exit(__doc__)
    with Pool(4) as p: cm = sum(p.map(part, [(sys.argv[1], i, i + 2500) for i in range(0, 10000, 2500)]))
    res = {"images": int(cm.sum()), "correct": int(np.trace(cm)), "accuracy_percent": round(100 * np.trace(cm) / cm.sum(), 2),
           "confusion_rows_true_cols_predicted": cm.tolist()}
    json.dump(res, open(os.path.join(HERE, "..", "results", "mnist_accuracy.json"), "w"), indent=1)
    print(res["correct"], "/", res["images"], "=", res["accuracy_percent"], "%")

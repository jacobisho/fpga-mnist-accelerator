# Trains a 784-32-10 network on MNIST, quantizes it to int8 and writes the files
# that the VHDL, the testbenches and the C baseline use.
import os
from pathlib import Path

import numpy as np
from sklearn.datasets import fetch_openml
from sklearn.neural_network import MLPClassifier

ROOT = Path(__file__).resolve().parent.parent
HIDDEN = 32
N_VECTORS = 200  # test images checked in simulation
N_DEMO = 16      # test images stored on the board


def infer(x, w1, b1, w2, b2, m, s):
    # integer only, the hardware has to match this exactly
    acc1 = x @ w1.T + b1
    hidden = np.clip((acc1 * m + (1 << (s - 1))) >> s, 0, 127)
    return hidden @ w2.T + b2


def vhdl_const(name, values):
    values = [str(v) for v in np.ravel(values)]
    rows = [", ".join(values[i:i + 16]) for i in range(0, len(values), 16)]
    body = ",\n        ".join(rows)
    return f"    constant {name} : int_vec(0 to {len(values) - 1}) := (\n        {body});\n"


def c_array(ctype, name, values):
    values = np.ravel(values)
    body = ",".join(str(v) for v in values)
    return f"static const {ctype} {name}[{len(values)}] = {{{body}}};\n"


def main():
    data_home = os.environ.get("MNIST_DATA", ROOT / "data")
    x, y = fetch_openml("mnist_784", version=1, return_X_y=True,
                        as_frame=False, data_home=data_home)
    x = x.astype(np.int64)
    y = y.astype(np.int64)
    x_train, y_train, x_test, y_test = x[:60000], y[:60000], x[60000:], y[60000:]

    net = MLPClassifier(hidden_layer_sizes=(HIDDEN,), batch_size=128, max_iter=25,
                        early_stopping=True, random_state=1)
    net.fit(x_train / 255, y_train)
    float_acc = net.score(x_test / 255, y_test)

    # pixels become 0..127 so they fit a signed byte
    q_train = (x_train * 127 + 127) // 255
    q_test = (x_test * 127 + 127) // 255

    w1, w2 = net.coefs_[0].T, net.coefs_[1].T
    b1, b2 = net.intercepts_
    in_scale = 1 / 127
    w1_scale = np.abs(w1).max() / 127
    w2_scale = np.abs(w2).max() / 127
    # hidden scale comes from the training images, ignoring the rare largest values
    hidden = np.maximum(0, x_train[:10000] / 255 @ w1.T + b1)
    h_scale = np.percentile(hidden, 99.99) / 127

    qw1 = np.round(w1 / w1_scale).astype(np.int64)
    qw2 = np.round(w2 / w2_scale).astype(np.int64)
    qb1 = np.round(b1 / (in_scale * w1_scale)).astype(np.int64)
    qb2 = np.round(b2 / (h_scale * w2_scale)).astype(np.int64)

    # layer 1 rescale as (acc * m) >> s, with m using 15 bits
    ratio = in_scale * w1_scale / h_scale
    s = 14 - int(np.floor(np.log2(ratio)))
    m = int(round(ratio * 2 ** s))
    if m == 2 ** 15:
        m, s = m // 2, s - 1

    logits = infer(q_test, qw1, qb1, qw2, qb2, m, s)
    pred = logits.argmax(axis=1)
    int_acc = (pred == y_test).mean()
    print(f"float accuracy {100 * float_acc:.2f}%")
    print(f"int8 accuracy  {100 * int_acc:.2f}%  (M={m}, S={s})")

    (ROOT / "rtl/weights_pkg.vhd").write_text(
        "-- Written by python/train.py\n"
        "package weights_pkg is\n"
        "    type int_vec is array (natural range <>) of integer;\n\n"
        "    constant N_IN : natural := 784;\n"
        f"    constant N_HIDDEN : natural := {HIDDEN};\n"
        "    constant N_OUT : natural := 10;\n"
        f"    constant RQ_MULT : natural := {m};\n"
        f"    constant RQ_SHIFT : natural := {s};\n\n"
        + vhdl_const("W1", qw1) + vhdl_const("B1", qb1)
        + vhdl_const("W2", qw2) + vhdl_const("B2", qb2)
        + "end package;\n")

    (ROOT / "rtl/images_pkg.vhd").write_text(
        "-- Written by python/train.py. The first MNIST test images, scaled to 0..127.\n"
        "use work.weights_pkg.all;\n\n"
        "package images_pkg is\n"
        f"    constant N_IMAGES : natural := {N_DEMO};\n\n"
        + vhdl_const("IMAGES", q_test[:N_DEMO]) + vhdl_const("LABELS", y_test[:N_DEMO])
        + "end package;\n")

    # one image per line: label, predicted class, 10 logits, 784 pixels
    with open(ROOT / "tb/vectors.txt", "w") as f:
        for i in range(N_VECTORS):
            row = [y_test[i], pred[i], *logits[i], *q_test[i]]
            f.write(" ".join(str(v) for v in row) + "\n")

    (ROOT / "cpu/model.h").write_text(
        "// Written by python/train.py\n#include <stdint.h>\n"
        f"#define N_IN 784\n#define N_HIDDEN {HIDDEN}\n#define N_OUT 10\n"
        f"#define N_TEST {len(y_test)}\n#define RQ_MULT {m}\n#define RQ_SHIFT {s}\n"
        + c_array("int8_t", "W1", qw1) + c_array("int32_t", "B1", qb1)
        + c_array("int8_t", "W2", qw2) + c_array("int32_t", "B2", qb2)
        + c_array("int8_t", "images", q_test) + c_array("uint8_t", "labels", y_test))


if __name__ == "__main__":
    main()

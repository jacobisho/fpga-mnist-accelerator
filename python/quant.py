"""Integer-only reference model. This is the "golden" model the VHDL must match bit-for-bit.

Network: 784 -> HIDDEN (ReLU) -> 10, int8 weights, int8 activations, int32 accumulators.

  x_q   = round(pixel/255 * 127)                     in [0, 127]
  acc1  = b1_q + sum_i x_q[i] * W1_q[n, i]            int32
  h_q   = clamp((acc1 * m1 + 2^(s1-1)) >> s1, 0, 127) fixed-point requantize + ReLU
  acc2  = b2_q + sum_j h_q[j] * W2_q[k, j]            int32
  class = argmax(acc2)                                first index wins on ties
"""
import numpy as np


def quantize_input(pixels_u8):
    """uint8 pixels (0..255) -> int8 activations (0..127)."""
    return np.round(pixels_u8.astype(np.float64) / 255.0 * 127.0).astype(np.int64)


def requant(acc, m, s):
    # Python's >> on negative ints floors, same as VHDL shift_right on signed.
    return np.clip((acc * m + (1 << (s - 1))) >> s, 0, 127)


def forward(x_q, q):
    """x_q: (N, 784) int64. q: dict from train_quantize.py. Returns (logits, classes)."""
    acc1 = x_q @ q["W1"].T + q["b1"]
    h_q = requant(acc1, q["m1"], q["s1"])
    acc2 = h_q @ q["W2"].T + q["b2"]
    return acc2, np.argmax(acc2, axis=1)

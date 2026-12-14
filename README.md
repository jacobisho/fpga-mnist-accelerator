# FPGA MNIST Accelerator (VHDL, DE10-Standard)

A quantized neural network that classifies handwritten digits, written from scratch in VHDL for the Cyclone V FPGA on a Terasic DE10-Standard. The hardware gives **bit-exact** results against a Python integer model and is timed against a C version running on a CPU.

| | |
|---|---|
| Network | 784 → 32 (ReLU) → 10 MLP, 25,408 int8 weights + 42 int32 biases |
| Accuracy (10k MNIST test images) | **96.73%** float32, **96.73%** int8 (no loss from quantization) |
| Latency, 32 MAC lanes @ 50 MHz | **838 cycles = 16.8 µs** per image |
| Verification | 200 test images × 10 logits + class: **0 mismatches** vs. Python, at every lane count |

<!-- TODO: add a photo or GIF of the board showing HEX0 = prediction -->

## How it works

```mermaid
flowchart LR
    subgraph Host["de10_top (board demo)"]
        SW["SW[3:0] picks image"] --> IMG["Image ROM\n16 test digits"]
        KEY["KEY0"] --> LOAD["Loader FSM"]
        IMG --> LOAD
    end
    LOAD -->|784 pixels| XRAM["Input buffer\n(block RAM)"]
    subgraph Accel["mlp_accel"]
        XRAM --> MAC
        WROM["Per-lane weight ROMs\n(32 × M10K)"] --> MAC["32 parallel MAC lanes\nint8 × int8 → int32"]
        MAC --> RQ["Requantize + ReLU\n(acc × M) >> S, clamp 0..127"]
        RQ --> HREG["Hidden regs (32 × int8)"]
        HREG -->|layer 2 reuses the same lanes| MAC
        MAC --> ARG["Argmax"]
    end
    ARG --> HEX["HEX0 prediction\nHEX1 label\nHEX5-2 cycle count"]
```

- **Lanes.** `LANES` neurons are computed at once, each with its own weight ROM so every lane can read in the same clock. Neuron *n* lives in lane *n mod LANES*. One pass streams all 784 inputs through every lane.
- **Pipeline.** Address → ROM/activation read → multiply → accumulate. That's one MAC per lane per clock once the pipeline fills, plus 3 cycles to drain.
- **Same lanes for both layers.** Layer 1 writes 32 int8 hidden values to registers, then layer 2 runs on the same MACs with different ROMs.
- **No floating point in hardware.** Scaling between layers is one integer multiply and a shift: `clamp((acc × 29730 + 2²⁵) >> 26, 0, 127)`. Python picks the constants.

## Results

### Lanes vs. latency (from simulation, 50 MHz clock)

| MAC lanes | Cycles / image | Latency @ 50 MHz | Images / s |
|---:|---:|---:|---:|
| 1 | 25,670 | 513 µs | 1,948 |
| 4 | 6,444 | 129 µs | 7,760 |
| 8 | 3,246 | 64.9 µs | 15,400 |
| 16 | 1,628 | 32.6 µs | 30,700 |
| 32 | 838 | 16.8 µs | 59,700 |

Doubling the lanes almost exactly halves the latency. The ~22 cycles of fixed overhead (bias load, drain, requantize, argmax) are the only thing that doesn't scale.

### FPGA vs. CPU

| Platform | Latency / image | Notes |
|---|---:|---|
| FPGA, 32 lanes @ 50 MHz | 16.8 µs | cycle count from simulation; Fmax TBD |
| Apple M2, `-O2` | 0.48 µs | NEON auto-vectorized, ~3.5 GHz |
| Apple M2, `-O0` | 24.1 µs | scalar, unoptimized |
| DE10 ARM Cortex-A9 (HPS) @ 800 MHz | _TODO_ | same `cpu_ref.c` on the board's own CPU |

**The honest result:** a laptop CPU beats this design, because an M2 runs at 70× the clock with wide SIMD units. The fair comparison is the Cortex-A9 on the same chip. The FPGA's real advantages are fixed, deterministic latency, low power, and room to scale: 32 lanes use only a fraction of the chip's 112 DSP blocks, and the clock can be raised with a PLL.

## Run it

```bash
python3 -m venv .venv && .venv/bin/pip install -r python/requirements.txt
.venv/bin/python python/train_quantize.py      # trains, quantizes, writes rtl/ sim/ bench/ results/
./sim/run_sim.sh 32                            # nvc simulation, checks every logit vs. Python
cc -O2 -o bench/cpu_ref bench/cpu_ref.c && ./bench/cpu_ref
```

Then compile on the board: open `quartus/mnist_accel.qpf` in Quartus Prime Lite, add the DE10-Standard pin assignments, compile, and program. Flip `SW[3:0]` to choose an image and press `KEY0`.

## Layout

```
python/train_quantize.py  train + quantize + export weights as VHDL constants
python/quant.py           integer-only golden model (what the hardware must match)
rtl/mlp_accel.vhd         the accelerator (generic LANES)
rtl/de10_top.vhd          board demo: switches, button, 7-segment displays
sim/tb_mlp_accel.vhd      self-checking testbench, 200 images
sim/tb_de10_top.vhd       board-level testbench, presses KEY0 for 16 images
bench/cpu_ref.c           the same network in C for CPU timing
```

## What I learned

<!-- Write this in your own words. Prompts to answer: -->
- _Why did int8 quantization lose no accuracy here, and how did you pick the hidden-layer scale (calibrating on the 99.99th percentile)?_
- _Why does every lane need its own ROM? (Block RAMs have 1–2 read ports.)_
- _What made the testbench trustworthy? (A Python model that matches bit for bit, plus a deliberately corrupted vector that must fail.)_
- _What would you change to beat the Cortex-A9 by 10×?_

## Next steps

- [ ] Compile in Quartus: record Fmax, ALMs, M10Ks and DSPs in this README
- [ ] Time `cpu_ref.c` on the HPS Cortex-A9
- [ ] Photo/GIF of the board classifying a digit
- [ ] Run the accelerator from the HPS over the Avalon bus (Platform Designer) for an end-to-end latency number
- [ ] Try 64 lanes, plus a PLL at 100+ MHz

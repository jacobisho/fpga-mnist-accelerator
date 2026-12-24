# MNIST accelerator in VHDL

An int8 784-32-10 neural network that recognizes handwritten digits, written in VHDL-2008 for the Terasic DE10-Standard (Cyclone V 5CSXFC6D6F31C6, 50 MHz). It has been simulated with nvc. It has not been compiled in Quartus or run on the board.

## How it works

`python/train.py` trains the network with scikit-learn, converts weights and pixels to 8 bits, and writes them out as VHDL packages along with test vectors and a C header. Hidden values are scaled back to 8 bits with one integer multiply and a shift.

`rtl/mlp_accel.vhd` works on `LANES` neurons at once. Each lane has its own weight ROM, multiplier and 32-bit accumulator, and does one multiply-accumulate per clock. The ROMs hold the weights in the order they are used, so one address counter serves both layers. After each group the sums are stored one per clock, which needs only one requantize multiplier.

`rtl/de10_top.vhd` is the board demo.

| Control | Function |
| --- | --- |
| SW3-SW0 | pick one of 16 stored test images |
| KEY0 | classify it |
| KEY3 | reset |
| HEX0, HEX1 | prediction, true label |
| HEX5-HEX2 | cycle count in hex (0361 is 865) |
| LEDR0, LEDR9 | correct, busy |

## Running it

```
pip install -r requirements.txt
python python/train.py     # downloads MNIST into data/ the first time
./run_sim.sh               # needs nvc
cc -O2 -o cpu/baseline cpu/baseline.c && ./cpu/baseline
```

Set `MNIST_DATA` to use an existing scikit-learn data folder. For the board, open `quartus/mnist.qpf`. The pins are already assigned.

## Results

Accuracy on the 10,000 MNIST test images is 96.73% in floating point and 96.70% with 8-bit integers.

The testbench compares all 10 outputs, the predicted digit and the cycle counter for 200 test images against the Python integer model. There were no differences at any lane count below. A second testbench drives the switches and buttons of the top level for the 16 stored images.

Latency is the simulated cycle count at an assumed 50 MHz clock, from start to done.

| Lanes | Cycles | Latency |
| ---: | ---: | ---: |
| 1 | 25,577 | 511.5 us |
| 4 | 6,444 | 128.9 us |
| 8 | 3,261 | 65.2 us |
| 16 | 1,652 | 33.0 us |
| 32 | 865 | 17.3 us |

The same network in C takes 0.41 us per image on one core of an Apple M2 (`cc -O2`), so the laptop is much faster than this design.

## Limits

- Whether it meets timing at 50 MHz, and how many DSP and memory blocks it uses, is unknown until it goes through Quartus.
- The latency above leaves out loading the image, which takes another 784 clocks.
- The buttons are synchronized but not debounced, so one press can run the same image more than once.
- The network size is fixed by the training script and the image port assumes 784 pixels.

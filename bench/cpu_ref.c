// cpu_ref.c: the same int8 network on a CPU, for timing against the FPGA.
// Build:  cc -O2 -o cpu_ref cpu_ref.c        (or on the DE10's ARM HPS: gcc -O2 -mcpu=cortex-a9)
// Uses the weights and 10k test images exported by python/train_quantize.py.
#include <stdio.h>
#include <time.h>
#include "model.h"

static int infer(const int8_t *x, int32_t *logits) {
    int8_t h[N_HIDDEN];
    for (int n = 0; n < N_HIDDEN; n++) {
        int32_t acc = B1[n];
        const int8_t *w = &W1[n * N_IN];
        for (int i = 0; i < N_IN; i++) acc += x[i] * w[i];
        int64_t t = ((int64_t)acc * M1 + (1LL << (S1 - 1))) >> S1;
        h[n] = t < 0 ? 0 : (t > 127 ? 127 : (int8_t)t);
    }
    int best = 0;
    for (int k = 0; k < N_OUT; k++) {
        int32_t acc = B2[k];
        for (int j = 0; j < N_HIDDEN; j++) acc += h[j] * W2[k * N_HIDDEN + j];
        logits[k] = acc;
        if (acc > logits[best]) best = k;
    }
    return best;
}

static double now_s(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

int main(void) {
    int32_t logits[N_OUT];
    int correct = 0;
    volatile int sink = 0;

    for (int i = 0; i < N_TEST; i++)                       // accuracy pass
        correct += infer(&TEST_X[i * N_IN], logits) == TEST_Y[i];

    const int reps = 5;                                    // timing pass
    double t0 = now_s();
    for (int r = 0; r < reps; r++)
        for (int i = 0; i < N_TEST; i++)
            sink += infer(&TEST_X[i * N_IN], logits);
    double us = (now_s() - t0) / (reps * N_TEST) * 1e6;

    printf("accuracy: %.2f%% (%d/%d)\n", 100.0 * correct / N_TEST, correct, N_TEST);
    printf("latency:  %.2f us/image (single thread, batch 1)\n", us);
    return 0;
}

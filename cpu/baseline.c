// The same integer network in C, to compare against the hardware.
//   cc -O2 -o cpu/baseline cpu/baseline.c
#include <stdio.h>
#include <time.h>
#include "model.h"

static int classify(const int8_t *x) {
    int8_t hidden[N_HIDDEN];
    for (int n = 0; n < N_HIDDEN; n++) {
        int32_t acc = B1[n];
        for (int i = 0; i < N_IN; i++)
            acc += W1[n * N_IN + i] * x[i];
        int64_t t = ((int64_t)acc * RQ_MULT + (1LL << (RQ_SHIFT - 1))) >> RQ_SHIFT;
        hidden[n] = t < 0 ? 0 : t > 127 ? 127 : t;
    }

    int best = 0;
    int32_t best_acc = 0;
    for (int n = 0; n < N_OUT; n++) {
        int32_t acc = B2[n];
        for (int i = 0; i < N_HIDDEN; i++)
            acc += W2[n * N_HIDDEN + i] * hidden[i];
        if (n == 0 || acc > best_acc) {
            best = n;
            best_acc = acc;
        }
    }
    return best;
}

int main(void) {
    const int passes = 20;
    int correct = 0;
    struct timespec t0, t1;

    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (int p = 0; p < passes; p++)
        for (int k = 0; k < N_TEST; k++)
            correct += classify(&images[k * N_IN]) == labels[k];
    clock_gettime(CLOCK_MONOTONIC, &t1);

    double s = (t1.tv_sec - t0.tv_sec) + (t1.tv_nsec - t0.tv_nsec) * 1e-9;
    printf("accuracy %.2f%%\n", 100.0 * correct / (passes * N_TEST));
    printf("%.3f us per image\n", s / (passes * N_TEST) * 1e6);
    return 0;
}

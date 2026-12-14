#!/usr/bin/env bash
# Simulate the accelerator with nvc and check it against the Python model.
# Usage: ./run_sim.sh [LANES]   (default 32)
set -euo pipefail
cd "$(dirname "$0")"
LANES=${1:-32}
WORK=build/lanes$LANES
mkdir -p "$WORK"
nvc --std=2008 --work="$WORK/work" -L "$WORK" -M 256m \
  -a ../rtl/mlp_weights_pkg.vhd ../rtl/mlp_accel.vhd tb_mlp_accel.vhd \
  -e -gLANES="$LANES" tb_mlp_accel \
  -r --exit-severity=error 2>&1 | grep -E "RESULT|rror|got" || true

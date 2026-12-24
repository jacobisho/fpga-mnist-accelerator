#!/usr/bin/env bash
# Simulates the accelerator at several lane counts, then the board top, with nvc.
# Stops with a nonzero exit code on a compile error or any mismatch.
#   ./run_sim.sh          lanes 1 4 8 16 32
#   ./run_sim.sh 8 16     only these
set -euo pipefail
cd "$(dirname "$0")"

vectors=${VECTORS:-tb/vectors.txt}
if [ ! -f "$vectors" ]; then
    echo "$vectors not found, run python/train.py first" >&2
    exit 1
fi
if [ $# -eq 0 ]; then
    set -- 1 4 8 16 32
fi

mkdir -p sim_build
nvc_cmd() {
    nvc --std=2008 -M 512m -H 512m --work=sim_build/work "$@"
}

nvc_cmd -a rtl/weights_pkg.vhd rtl/images_pkg.vhd rtl/mlp_accel.vhd rtl/hex7seg.vhd \
    rtl/de10_top.vhd tb/tb_core.vhd tb/tb_top.vhd

for lanes in "$@"; do
    nvc_cmd -e -gLANES="$lanes" -gVECTORS="$vectors" tb_core -r
done
nvc_cmd -e -gVECTORS="$vectors" tb_top -r
echo "all simulations passed"

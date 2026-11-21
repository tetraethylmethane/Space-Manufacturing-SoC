#!/usr/bin/env bash
# Run the program reload test (sw/c/tests/reload_test) on a Verilator model,
# with the program's own image in the simulated flash at 0x380000.
# Usage: run_reload_test.sh [simulator]   (default: the sim target build)
set -uo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
sim="${1:-$HOME/space-am-soc-sim/sim-verilator/Vtop_verilator}"
elf="$repo/sw/c/build/tests/reload_test"
run="$HOME/space-am-soc-reload"
mkdir -p "$run" && cd "$run" && rm -f ./*.log
len=$(python3 "$repo/util/make_flash_image.py" "$elf" "$run/reload_test.img") || exit 1
timeout 120 "$sim" --meminit=ram,"$elf" +flash_image="$run/reload_test.img.hex" \
  +flash_image_len="$len" > sim_stdout.txt 2>&1
cat ibex_demo_system.log
grep -q "^PASS reload" ibex_demo_system.log

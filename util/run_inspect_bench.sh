#!/usr/bin/env bash
# Run the inspection benchmark (sw/c/tests/inspect_bench) on a Verilator
# model: checks the networks against the integer reference and prints cycles
# per MAC. A run is about 25 M simulated cycles (about 9 minutes).
# Usage: run_inspect_bench.sh [simulator]   (default: the sim target build)
set -uo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
sim="${1:-$HOME/space-am-soc-sim/sim-verilator/Vtop_verilator}"
elf="$repo/sw/c/build/tests/inspect_bench"
run="$(mktemp -d)"
cd "$run" && "$sim" --meminit=ram,"$elf" > sim_stdout.txt 2>&1
grep -h "^INSPECT" ibex_demo_system.log
grep -q "^INSPECT: PASS" ibex_demo_system.log
status=$?
rm -rf "$run"
exit $status

#!/usr/bin/env bash
# Run the software-in-the-loop test (sw/c/tests/printer_sil) against the
# printer plant model, and check both what the firmware reports and what the
# model says the printer did.
# The camera check there images the L with the head over it, so the model's
# carriage is left out of the image (+printer_head_mm=0).
# Usage: run_printer_sil.sh [simulator] [extra plusargs...]
#   default simulator: the sim_printer build in ~/space-am-soc-printer
#   e.g. run_printer_sil.sh "" +printer_fault=tc0_open
# Writes printer_trace.csv (position, temperatures, heater duty every 5 ms of
# simulated time) next to the logs.
set -uo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
sim="${1:-}"
[ -n "$sim" ] || sim="$HOME/space-am-soc-printer/sim_printer-verilator/Vtop_verilator"
shift || true
elf="$repo/sw/c/build/tests/printer_sil"
run="$HOME/space-am-soc-printer/run"
mkdir -p "$run" && cd "$run" && rm -f ./*.log printer_trace.csv
timeout 1800 "$sim" --meminit=ram,"$elf" +printer_speedup=5000 \
  +printer_head_mm=0 +printer_trace=printer_trace.csv "$@" > sim_stdout.txt 2>&1
cat ibex_demo_system.log
grep "^printer:" sim_stdout.txt
ok=1
grep -q "^PRINTER_SIL: PASS" ibex_demo_system.log || ok=0
# The model's view: at X 2, Y 2, Z 0.2 mm, nothing lost or crashed. X and Y
# home one step (0.0125 mm) past their endstops' trigger point, so they are
# checked to 0.05 mm.
awk '/^printer: position/ { x = $4; y = $6; z = $8;
       if (x < 1.95 || x > 2.05 || y < 1.95 || y > 2.05 || z < 0.195 || z > 0.205) exit 1;
       found = 1 }
     END { exit !found }' sim_stdout.txt || ok=0
grep -q "crashes 0, stalls 0, steps while disabled 0, skipped 0, cold extrusion 0" sim_stdout.txt || ok=0
grep -q "SPI timing errors 0" sim_stdout.txt || ok=0
[ $ok = 1 ] && echo "run_printer_sil: PASS" || echo "run_printer_sil: FAILED"
[ $ok = 1 ]

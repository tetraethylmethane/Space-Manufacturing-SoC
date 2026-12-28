#!/usr/bin/env bash
# Fault campaign on the printer firmware: util/fault_campaign.py with the
# printer_fi build (sw/c/printer, jobs/fi_job.gcode) on the sim_fi_printer
# model of one configuration (util/build_printer_sim.sh <cfg> fi).
# Usage: run_printer_fi.sh <config 0-4> [runs per target] [targets]
#   e.g. run_printer_fi.sh 1 40 rf,pc,ram
# The model starts hot, so a run is one layer and its inspection; ram faults
# hit every data symbol of the firmware. Writes results/fault_injection/fi_printer_C<cfg>.csv.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
cfg="${1:?config 0-4}"
runs="${2:-40}"
targets="${3:-rf,instr,pc,ram}"
sim="$HOME/space-am-soc-fip$cfg/sim_fi_printer-verilator/Vtop_verilator"
mkdir -p "$repo/results/fault_injection"
exec python3 "$repo/util/fault_campaign.py" --label "C$cfg" \
  --elf "$repo/sw/c/build/printer/printer_fi" --sim "$sim" \
  --plusargs "+printer_speedup=5000 +printer_motion_speedup=10 +printer_t0_hot=200 +printer_t0_bed=60 +printer_t0_chamber=35" \
  --ram-symbols '.*' --targets "$targets" --runs "$runs" \
  --out "$repo/results/fault_injection/fi_printer_C$cfg.csv" "${@:4}"

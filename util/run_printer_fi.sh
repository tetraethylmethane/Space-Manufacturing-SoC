#!/usr/bin/env bash
# Fault campaign on the printer firmware: util/fault_campaign.py with the
# printer_fi build (sw/c/printer, jobs/fi_job.gcode) on the sim_fi_printer
# model of one configuration (util/build_printer_sim.sh <cfg> fi).
# Usage: run_printer_fi.sh <config 0-4> [runs per target] [targets] [fault_campaign.py options]
#   e.g. run_printer_fi.sh 1 40 rf,pc,ram
#        JOB=fi4 run_printer_fi.sh 2 100 rf,instr,pc,ram,core,periph --width 2
# The model starts hot, so a run is one layer and its inspection; ram faults
# hit every data symbol of the firmware. Writes results/fault_injection/fi_printer_C<cfg>.csv.
# With JOB=fi4 a run is the whole four-layer job (jobs/fi_job4.gcode, about
# 70 M cycles) and the results go to fi_printer4_C<cfg>[_w<width>].csv; the
# LAYERS and VERDICTS columns then give the work done before a failure and
# any wrong layer decision.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
cfg="${1:?config 0-4}"
runs="${2:-40}"
targets="${3:-rf,instr,pc,ram}"
sim="$HOME/space-am-soc-fip$cfg/sim_fi_printer-verilator/Vtop_verilator"
job="${JOB:-fi}"
case "$job" in
  fi)  elf="$repo/sw/c/build/printer/printer_fi";  name="fi_printer_C$cfg" ;;
  fi4) elf="$repo/sw/c/build/printer/printer_fi4"; name="fi_printer4_C$cfg" ;;
  *)   echo "JOB must be fi or fi4" >&2; exit 2 ;;
esac
width=1
args=("${@:4}")
for ((i = 0; i < ${#args[@]}; i++)); do
  [ "${args[$i]}" = --width ] && width="${args[$((i + 1))]}"
done
[ "$width" != 1 ] && name="${name}_w$width"
mkdir -p "$repo/results/fault_injection"
exec python3 "$repo/util/fault_campaign.py" --label "C$cfg" \
  --elf "$elf" --sim "$sim" \
  --plusargs "+printer_speedup=5000 +printer_motion_speedup=10 +printer_t0_hot=200 +printer_t0_bed=60 +printer_t0_chamber=35" \
  --ram-symbols '.*' --targets "$targets" --runs "$runs" \
  --out "$repo/results/fault_injection/$name.csv" "${@:4}"

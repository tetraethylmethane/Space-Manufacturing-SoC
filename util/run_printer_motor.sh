#!/usr/bin/env bash
# Run printer_motor_sil (sw/c/printer, jobs/motor_job.gcode), the motor bench
# test's sequence, against the printer model set up as the one-motor rig
# (+printer_rig: Y and Z endstops held triggered). Checks that the job runs
# with only the X endstop working, and that every homing of X after the
# first reports, in its H record, the endstop within MAX_STEPS steps of where
# the firmware expected it. With +printer_fault=x_skip (motor A loses one step
# in ten) the H records show the lost steps and the check fails, as it should.
# Usage: run_printer_motor.sh [simulator] [extra plusargs...]
# Logs go to ~/space-am-soc-printer/run-motor, or to $PRINTER_RUN if set.
set -uo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
sim="${1:-}"
[ -n "$sim" ] || sim="$HOME/space-am-soc-printer/sim_printer-verilator/Vtop_verilator"
shift || true
elf="$repo/sw/c/build/printer/printer_motor_sil"
run="${PRINTER_RUN:-$HOME/space-am-soc-printer/run-motor}"
MAX_STEPS=${MAX_STEPS:-1}
mkdir -p "$run" && cd "$run" && rm -f ./*.log printer_trace.csv
timeout 1800 "$sim" --meminit=ram,"$elf" +printer_speedup=5000 +printer_motion_speedup=10 \
  +printer_rig "$@" > sim_stdout.txt 2>&1
log=ibex_demo_system.log
grep -v "^[TE]," "$log"
grep "^printer:" sim_stdout.txt

ok=1
check() { if ! eval "$2"; then echo "run_printer_motor: FAIL $1"; ok=0; fi; }
check "job end" 'grep -q "^printer: job end, running," "$log"'
check "no F record" '! grep -q "^F," "$log"'
check "no error answer" '! grep -q "^error" "$log"'
# H,<ms>,X,<steps>,<um>,<referenced>: seven homings of X (G28, four for
# repeatability, one after the moves like a print and one after the moves at
# maximum feed), the first not referenced, the other six within MAX_STEPS.
check "seven X homings" '[ "$(grep -c "^H,[0-9]*,X," "$log")" = 7 ]'
check "first not referenced" '[ "$(grep "^H,[0-9]*,X," "$log" | head -1 | cut -d, -f6)" = 0 ]'
check "steps lost or gained at most $MAX_STEPS" 'grep "^H,[0-9]*,X," "$log" | tail -n +2 |
  awk -F, -v m="$MAX_STEPS" "{ s = \$4 < 0 ? -\$4 : \$4; if (\$6 != 1 || s > m) bad = 1; n++ }
                             END { exit bad || n != 6 }"'
check "model counts" 'grep -q "crashes 0, stalls 0, steps while disabled 0, skipped 0, cold extrusion 0" sim_stdout.txt'
[ $ok = 1 ] && echo "run_printer_motor: PASS" || echo "run_printer_motor: FAILED"
[ $ok = 1 ]

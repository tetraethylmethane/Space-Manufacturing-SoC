#!/usr/bin/env bash
# Run the printer firmware (sw/c/printer, printer_job_sil) on its compiled-in
# job (sw/c/printer/jobs/sil_job.gcode) against the printer model.
# Usage: run_printer_job.sh [simulator] [extra plusargs...]
#   default simulator: the sim_printer build in ~/space-am-soc-printer
#   e.g. run_printer_job.sh "" +printer_fault=under_extrusion
# Without a +printer_fault it checks a clean print: every layer inspected and
# good, no fault or error, nothing lost in the model, and the head where the
# job left it. With one it prints what the firmware saw and did, for reading.
# Logs and printer_trace.csv go to ~/space-am-soc-printer/run-job, or to
# $PRINTER_RUN if set (for runs side by side).
set -uo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
sim="${1:-}"
[ -n "$sim" ] || sim="$HOME/space-am-soc-printer/sim_printer-verilator/Vtop_verilator"
shift || true
elf="$repo/sw/c/build/printer/printer_job_sil"
run="${PRINTER_RUN:-$HOME/space-am-soc-printer/run-job}"
mkdir -p "$run" && cd "$run" && rm -f ./*.log printer_trace.csv
timeout 3600 "$sim" --meminit=ram,"$elf" +printer_speedup=5000 +printer_motion_speedup=10 \
  +printer_trace=printer_trace.csv "$@" > sim_stdout.txt 2>&1
log=ibex_demo_system.log
grep -v "^[TE]," "$log"
grep "^printer:" sim_stdout.txt

case " $* " in
  *" +printer_fault="*) exit 0 ;;
esac

ok=1
check() { if ! eval "$2"; then echo "run_printer_job: FAIL $1"; ok=0; fi; }
check "job end" 'grep -q "^printer: job end, running, layers inspected 4, defective 0, flow 100%" "$log"'
check "every layer good" '[ "$(grep -c "^L,[0-9]*,[0-3],-,-,good,continue," "$log")" = 4 ]'
check "no F record" '! grep -q "^F," "$log"'
check "no error answer" '! grep -q "^error" "$log"'
check "planner underruns" 'grep -q "planner underruns 0$" "$log"'
check "T records" 'grep -q "^T," "$log"'
# The model: nothing lost, and at X 60, Y 40, Z 5 mm (X and Y home one step,
# 0.0125 mm, past the trigger point).
check "model position" 'awk "/^printer: position/ { x = \$4; y = \$6; z = \$8;
       if (x < 59.95 || x > 60.05 || y < 39.95 || y > 40.05 || z < 4.995 || z > 5.005) exit 1;
       found = 1 } END { exit !found }" sim_stdout.txt'
check "model counts" 'grep -q "crashes 0, stalls 0, steps while disabled 0, skipped 0, cold extrusion 0" sim_stdout.txt'
check "SPI timing" 'grep -q "SPI timing errors 0" sim_stdout.txt'
[ $ok = 1 ] && echo "run_printer_job: PASS" || echo "run_printer_job: FAILED"
[ $ok = 1 ]

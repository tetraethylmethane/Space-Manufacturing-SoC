#!/usr/bin/env bash
# Run printer_step_sil (sw/c/printer, jobs/step_job.gcode) against the printer
# model: the hot end heats to 220 C and is then lowered to 200 C. Checks that
# lowering the set point raises no fault, and that from the moment the hot end
# comes down into the 3 C band around 200 C until the job ends it stays above
# 200 C less MAX_DIP_C. Usage: run_printer_step.sh [simulator] [extra plusargs...]
# Logs and printer_trace.csv go to ~/space-am-soc-printer/run-step.
set -uo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
sim="${1:-}"
[ -n "$sim" ] || sim="$HOME/space-am-soc-printer/sim_printer-verilator/Vtop_verilator"
shift || true
elf="$repo/sw/c/build/printer/printer_step_sil"
run="${PRINTER_RUN:-$HOME/space-am-soc-printer/run-step}"
MAX_DIP_C=${MAX_DIP_C:-1.0}
mkdir -p "$run" && cd "$run" && rm -f ./*.log printer_trace.csv
timeout 1800 "$sim" --meminit=ram,"$elf" +printer_speedup=5000 \
  +printer_trace=printer_trace.csv +printer_log=1000 "$@" > sim_stdout.txt 2>&1
log=ibex_demo_system.log
grep -v "^[TE]," "$log"
grep "^printer:" sim_stdout.txt

ok=1
check() { if ! eval "$2"; then echo "run_printer_step: FAIL $1"; ok=0; fi; }
check "job end" 'grep -q "^printer: job end, running," "$log"'
check "no F record" '! grep -q "^F," "$log"'
check "no error answer" '! grep -q "^error" "$log"'
# From the trace: the peak, then the window from the first reading at or below
# 203 C to the last one with the heater on (the job ends with it off).
dip=$(awk -F, 'NR > 1 { t[NR] = $7; d[NR] = $10; n = NR }
  END {
    top = 2; for (i = 2; i <= n; i++) if (t[i] > t[top]) top = i
    if (t[top] < 210) { print "none"; exit }
    for (i = top; i <= n; i++) if (t[i] <= 203) { a = i; break }
    for (i = n; i > a; i--) if (d[i] > 0) { b = i; break }
    if (!a || !b) { print "none"; exit }
    lo = 1000; for (i = a; i <= b; i++) if (t[i] < lo) lo = t[i]
    printf "%.2f\n", lo < 200 ? 200 - lo : 0 }' printer_trace.csv)
echo "run_printer_step: dip below 200 C: ${dip%% *} C"
check "dip at most $MAX_DIP_C C" 'awk -v d="${dip%% *}" -v m="$MAX_DIP_C" "BEGIN { exit !(d != \"none\" && d <= m) }"'
[ $ok = 1 ] && echo "run_printer_step: PASS" || echo "run_printer_step: FAILED"
[ $ok = 1 ]

#!/usr/bin/env bash
# Build the Verilator simulator with the printer plant model.
# Usage: build_printer_sim.sh [HardenConfig] [fi]   (default 0)
#   without fi: the sim_printer target, for util/run_printer_sil.sh and
#     util/run_printer_job.sh, in ~/space-am-soc-printer;
#   with fi: the sim_fi_printer target (the fault injector as well), for the
#     fault campaign on the printer firmware, in ~/space-am-soc-fip<HardenConfig>.
set -euo pipefail
export PATH="$HOME/tools/rv32/bin:$HOME/.local/bin:$PATH"
cd "$(dirname "$0")/.."
cfg="${1:-0}"
if [ "${2:-}" = fi ]; then
  target=sim_fi_printer
  root="$HOME/space-am-soc-fip$cfg"
else
  target=sim_printer
  root="$HOME/space-am-soc-printer"
fi
fusesoc --cores-root=. run --build-root="$root" \
  --target=$target --tool=verilator --setup --build lowrisc:ibex:demo_system \
  --HardenConfig="$cfg"
echo "Simulator: $root/$target-verilator/Vtop_verilator"

#!/usr/bin/env bash
# Build the Verilator simulator with the printer plant model (sim_printer
# target), for util/run_printer_sil.sh. Output goes to ~/space-am-soc-printer.
# Usage: build_printer_sim.sh [HardenConfig]   (default 0)
set -euo pipefail
export PATH="$HOME/tools/rv32/bin:$HOME/.local/bin:$PATH"
cd "$(dirname "$0")/.."
fusesoc --cores-root=. run --build-root="$HOME/space-am-soc-printer" \
  --target=sim_printer --tool=verilator --setup --build lowrisc:ibex:demo_system \
  --HardenConfig="${1:-0}"
echo "Simulator: $HOME/space-am-soc-printer/sim_printer-verilator/Vtop_verilator"

#!/usr/bin/env bash
# Build the C firmware and produce RAM images (.vmem, baked into the bitstream) for
# hello_world (sw/c/build/demo/hello_world/demo.vmem) and the peripheral test
# (sw/c/build/tests/periph_test.vmem), and a 40 MHz set for the hardened
# builds and a 35 MHz set for C4; the same for the printer firmware
# (sw/c/build/printer/printer.vmem). Also builds periph_test_sim, printer_sil,
# printer_job_sil, printer_step_sil and printer_motor_sil for Verilator.
set -euo pipefail
export PATH="$HOME/tools/rv32/bin:$HOME/.local/bin:$PATH"
cd "$(dirname "$0")/.."
cmake -S sw/c -B sw/c/build -DCMAKE_BUILD_TYPE=Release >/dev/null
cmake --build sw/c/build --target demo periph_test periph_test_sim fi_workload reload_test sem_campaign \
  printer_sil printer printer_job_sil printer_step_sil printer_motor_sil -j"$(nproc)"
for elf in sw/c/build/demo/hello_world/demo sw/c/build/tests/periph_test sw/c/build/tests/sem_campaign \
           sw/c/build/printer/printer; do
  riscv32-unknown-elf-objcopy -O binary "$elf" "$elf.bin"
  python3 util/bin2vmem.py "$elf.bin" "$elf.vmem"
  riscv32-unknown-elf-size "$elf"
  echo "vmem: $elf.vmem ($(wc -l < "$elf.vmem") lines)"
done

# The same board images for the hardened builds, which run at 40 MHz
# (sw/c/build40/tests/periph_test.vmem, sem_campaign.vmem).
cmake -S sw/c -B sw/c/build40 -DCMAKE_BUILD_TYPE=Release -DSYSCLK_FREQ=40000000 >/dev/null
cmake --build sw/c/build40 --target periph_test sem_campaign printer -j"$(nproc)"
for elf in sw/c/build40/tests/periph_test sw/c/build40/tests/sem_campaign sw/c/build40/printer/printer; do
  riscv32-unknown-elf-objcopy -O binary "$elf" "$elf.bin"
  python3 util/bin2vmem.py "$elf.bin" "$elf.vmem"
  echo "vmem: $elf.vmem ($(wc -l < "$elf.vmem") lines)"
done

# The triplicated core (C4) does not meet 40 MHz and runs at 35 MHz
# (sw/c/build35/tests/periph_test.vmem, sem_campaign.vmem).
cmake -S sw/c -B sw/c/build35 -DCMAKE_BUILD_TYPE=Release -DSYSCLK_FREQ=35000000 >/dev/null
cmake --build sw/c/build35 --target periph_test sem_campaign printer -j"$(nproc)"
for elf in sw/c/build35/tests/periph_test sw/c/build35/tests/sem_campaign sw/c/build35/printer/printer; do
  riscv32-unknown-elf-objcopy -O binary "$elf" "$elf.bin"
  python3 util/bin2vmem.py "$elf.bin" "$elf.vmem"
  echo "vmem: $elf.vmem ($(wc -l < "$elf.vmem") lines)"
done

#!/usr/bin/env bash
# Build and run the block testbenches in dv/blocks with Verilator.
# Usage: run_block_tests.sh [timer|pwm|spi|i2c|xadc|motion|watchdog|qspi|cam|tguard|syswdt|errcnt|ramecc|ramecc_banked|reload|sem|
#                           pwm_tmr|motion_tmr|watchdog_tmr|tguard_tmr|syswdt_tmr ...]   (default: all)
# A name ending in _tmr builds that block with Tmr = 1 (voted state, C2 and up)
# and runs its testbench with random upsets injected into the voted copies.
# Exits non-zero if any testbench fails to build or does not print PASS.
set -uo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
out="$HOME/space-am-soc-blocks"
prim="$repo/vendor/lowrisc_ip/ip/prim/rtl"

common=("$repo/rtl/system/soc_pkg.sv" "$repo/rtl/system/tmr_reg.sv")
declare -A srcs=(
  [timer]="$repo/vendor/lowrisc_ibex/shared/rtl/timer.sv"
  [pwm]="$repo/rtl/system/pwm.sv $repo/rtl/system/pwm_wrapper.sv"
  [i2c]="$repo/rtl/system/i2c_host.sv $repo/dv/blocks/i2c_target.sv"
  [xadc]="$repo/rtl/system/xadc_host.sv $repo/dv/blocks/xadc_model.sv"
  [motion]="$repo/rtl/system/motion.sv"
  [watchdog]="$repo/rtl/system/watchdog.sv"
  [qspi]="$repo/rtl/system/qspi_stream.sv $repo/dv/blocks/qspi_flash_model.sv"
  [cam]="$repo/rtl/system/cam_capture.sv $repo/dv/blocks/ov7670_model.sv"
  [tguard]="$repo/rtl/system/thermal_guard.sv"
  [syswdt]="$repo/rtl/system/sys_wdt.sv"
  [errcnt]="$repo/rtl/system/err_counters.sv"
  [ramecc]="$prim/prim_ram_2p_pkg.sv $repo/vendor/lowrisc_ip/ip/prim_generic/rtl/prim_generic_ram_2p.sv $repo/dv/blocks/prim_ram_2p.sv $prim/prim_secded_inv_39_32_enc.sv $prim/prim_secded_inv_39_32_dec.sv $repo/rtl/system/ram_2p_banked.sv $repo/rtl/system/ram_ecc.sv"
  [ramecc_banked]="$prim/prim_ram_2p_pkg.sv $repo/vendor/lowrisc_ip/ip/prim_generic/rtl/prim_generic_ram_2p.sv $repo/dv/blocks/prim_ram_2p.sv $prim/prim_secded_inv_39_32_enc.sv $prim/prim_secded_inv_39_32_dec.sv $repo/rtl/system/ram_2p_banked.sv $repo/rtl/system/ram_ecc.sv"
  [reload]="$repo/rtl/system/qspi_stream.sv $repo/dv/blocks/qspi_flash_model.sv $repo/rtl/system/img_loader.sv"
  [sem]="$repo/rtl/system/sem_if.sv"
  [spi]="$prim/prim_util_pkg.sv $prim/prim_count_pkg.sv $prim/prim_count.sv $prim/prim_fifo_sync_cnt.sv $prim/prim_fifo_sync.sv $repo/rtl/system/spi_host.sv $repo/rtl/system/spi_top.sv"
)

blocks=("$@")
[ ${#blocks[@]} -eq 0 ] && blocks=(timer pwm spi i2c xadc motion watchdog qspi cam tguard syswdt errcnt ramecc ramecc_banked reload sem
                                pwm_tmr motion_tmr watchdog_tmr tguard_tmr syswdt_tmr)

failed=0
for name in "${blocks[@]}"; do
  b="${name%_tmr}"
  gen=()
  [ "$b" != "$name" ] && gen=(-GTmr=1)
  dir="$out/$name"
  mkdir -p "$dir"
  # shellcheck disable=SC2086
  if ! verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -j 2 \
        --top-module "tb_$b" -Mdir "$dir" -I"$repo/dv/blocks" -I"$prim" "${gen[@]}" \
        "${common[@]}" ${srcs[$b]} "$repo/dv/blocks/tb_$b.sv" > "$dir/build.log" 2>&1; then
    echo "FAIL tb_$b${gen[*]:+ (Tmr=1)}: build failed, see $dir/build.log"
    failed=1
    continue
  fi
  [ ${#gen[@]} -gt 0 ] && echo "tb_$b with Tmr=1 and upsets:"
  "$dir/Vtb_$b" | tee "$dir/run.log"
  grep -q "^PASS tb_$b" "$dir/run.log" || failed=1
done
exit $failed

# Build the Boolean Board bitstream with Windows Vivado from the project FuseSoC generated in WSL.
# Run util/setup_synth_boolean.sh (WSL) first. Program afterwards with: build_boolean.ps1 -Program
# -Dir programs another build instead, e.g. a board build made with util/board_build.tcl:
#   build_boolean.ps1 -Program -Dir build_dram_board_sem
param([switch]$Program, [string]$Dir = 'build\lowrisc_ibex_demo_system_0')
$ErrorActionPreference = 'Stop'
$vivado = 'C:\Xilinx\2025.1\Vivado\bin\vivado.bat'
$work   = Join-Path (Join-Path $PSScriptRoot '..') "$Dir\synth_boolean-vivado"
$name   = 'lowrisc_ibex_demo_system_0'
Set-Location $work

if ($Program) {
  $bit = "$name.bit"
  if (-not (Test-Path $bit)) { $bit = "$name.runs\impl_1\top_boolean.bit" }
  & $vivado -nojournal -log program.log -mode batch -source "${name}_pgm.tcl" -tclargs xc7s50csga324-1 $bit
  exit $LASTEXITCODE
}

if (-not (Test-Path "$name.xpr")) {
  & $vivado -nojournal -log project.log -mode batch -source "$name.tcl"
  if ($LASTEXITCODE -ne 0) { throw 'project creation failed' }
}
& $vivado -nojournal -log build.log -mode batch -source "${name}_run.tcl" "$name.xpr"
exit $LASTEXITCODE

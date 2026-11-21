# Build the baseline (SecureIbex=0) and the hardened core (SecureIbex=1) with
# the hierarchy kept, one after the other, and print the summary.
# FuseSoC setup runs in WSL first; then Vivado on Windows.
#   powershell -File util/hardening_builds.ps1 [-Vmem sw/c/build/tests/periph_test.vmem]
param([string]$Vmem = 'sw/c/build/tests/periph_test.vmem')
$ErrorActionPreference = 'Stop'
$repo   = Split-Path $PSScriptRoot -Parent
$vivado = 'C:\Xilinx\2025.1\Vivado\bin\vivado.bat'
$name   = 'lowrisc_ibex_demo_system_0'
foreach ($s in 0, 1) {
  $root = "build_hard$s"
  wsl.exe -e bash -lc "cd /mnt/c/work/space-am-soc && rm -rf $root && PATH=`$HOME/.local/bin:`$PATH fusesoc --cores-root=. run --build-root=$root --target=synth_boolean --setup lowrisc:ibex:demo_system --SRAMInitFile=C:/work/space-am-soc/$Vmem --SecureIbex=$s > /dev/null"
  if ($LASTEXITCODE -ne 0) { throw "fusesoc setup failed for SecureIbex=$s" }
  Push-Location (Join-Path $repo "$root\synth_boolean-vivado")
  & $vivado -nojournal -log project.log -mode batch -source "$name.tcl" | Out-Null
  & $vivado -nojournal -log hard.log -mode batch -source (Join-Path $repo 'util\hardening_build.tcl') -tclargs "$name.xpr" | Out-Null
  if ($LASTEXITCODE -ne 0) { Pop-Location; throw "Vivado failed for SecureIbex=$s" }
  Pop-Location
}
python (Join-Path $repo 'util\hardening_report.py') (Join-Path $repo 'build_hard0\synth_boolean-vivado') (Join-Path $repo 'build_hard1\synth_boolean-vivado')

# Build hardening configurations with the hierarchy kept, one after the
# other, and print the comparison. FuseSoC setup runs in WSL, Vivado on
# Windows. Each entry is "<HardenConfig>:<SysClkMHz>".
#   powershell -File util/hardening_builds.ps1 [-Builds 0:50,1:50,2:50,3:50,4:50,3:40,4:40]
param([string[]]$Builds = @('0:50', '1:50', '2:50', '3:50', '4:50', '3:40', '4:40'),
      [string]$Vmem = 'sw/c/build/tests/periph_test.vmem')
$ErrorActionPreference = 'Stop'
$repo   = Split-Path $PSScriptRoot -Parent
$vivado = 'C:\Xilinx\2025.1\Vivado\bin\vivado.bat'
$name   = 'lowrisc_ibex_demo_system_0'
$dirs   = @()
foreach ($b in $Builds) {
  $c, $mhz = $b.Split(':')
  $root = "build_hard_c${c}_${mhz}"
  wsl.exe -e bash -lc "cd /mnt/c/work/space-am-soc && rm -rf $root && PATH=`$HOME/.local/bin:`$PATH fusesoc --cores-root=. run --build-root=$root --target=synth_boolean --setup lowrisc:ibex:demo_system --SRAMInitFile=C:/work/space-am-soc/$Vmem --HardenConfig=$c --SysClkMHz=$mhz > /dev/null"
  if ($LASTEXITCODE -ne 0) { throw "fusesoc setup failed for $b" }
  $dir = Join-Path $repo "$root\synth_boolean-vivado"
  Push-Location $dir
  & $vivado -nojournal -log project.log -mode batch -source "$name.tcl" | Out-Null
  $extra = if ($c -eq '4') { 'nobrampwr' } else { '' }  # see hardening_build.tcl
  & $vivado -nojournal -log hard.log -mode batch -source (Join-Path $repo 'util\hardening_build.tcl') -tclargs "$name.xpr" $mhz $extra | Out-Null
  $ok = $LASTEXITCODE -eq 0
  Pop-Location
  if (-not $ok) { Write-Output "Vivado failed for $b"; continue }
  $dirs += $dir
}
python (Join-Path $repo 'util\hardening_report.py') @dirs

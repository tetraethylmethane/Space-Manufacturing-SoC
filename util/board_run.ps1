# Program one board build and record its UART output, then check the log.
#
#   .\util\board_run.ps1 -Dir build_dram_board_c2_40 -Port COM5
#   .\util\board_run.ps1 -Dir build_dram_board_sem -Port COM5      (SEM campaign)
#   .\util\board_run.ps1 -Dir build_dram_board_c1_40 -Port COM5 -NoProgram
#       (the board is already programmed: press its reset button once the
#        script says it is listening)
#
# The serial port is opened before the board is programmed, so the log starts
# with the first line the firmware prints. The run ends when the test has
# finished (the periph test's ALL PASS and three ticks, a FAILED line, or the
# SEM campaign's summary) or after -Seconds. Close PuTTY first: only one
# program can hold the COM port.
#
# The log goes to results/board/<Dir>_<yyyyMMdd-HHmm>.log and is then checked
# by util/check_board_log.py, which prints what passed and what to look at.
param(
  [Parameter(Mandatory = $true)][string]$Dir,
  [Parameter(Mandatory = $true)][string]$Port,
  [int]$Seconds = 0,
  [switch]$NoProgram
)
$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$sem  = $Dir -like '*sem*'
if ($Seconds -eq 0) { $Seconds = if ($sem) { 900 } else { 240 } }

$outDir = Join-Path $repo 'results\board'
New-Item -ItemType Directory -Force $outDir | Out-Null
$log = Join-Path $outDir ("{0}_{1}.log" -f $Dir, (Get-Date -Format 'yyyyMMdd-HHmm'))

$sp = New-Object System.IO.Ports.SerialPort $Port, 115200, 'None', 8, 'One'
$sp.ReadTimeout = 200
$sp.NewLine = "`n"
try { $sp.Open() } catch {
  Write-Error "Cannot open $Port. Is PuTTY (or another terminal) still holding it? Check the port in Device Manager."
}
Write-Output "Listening on $Port at 115200; log: $log"

$text = New-Object System.Text.StringBuilder
$job = $null
if (-not $NoProgram) {
  Write-Output "Programming $Dir (about a minute) ..."
  $job = Start-Job -ScriptBlock {
    param($r, $d)
    $o = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $r 'util\build_boolean.ps1') -Program -Dir $d 2>&1 | Out-String
    "$o`nEXIT:$LASTEXITCODE"
  } -ArgumentList $repo, $Dir
} else {
  Write-Output "Press the board's reset button now."
}

$start = Get-Date
$done = $false
$writer = New-Object System.IO.StreamWriter($log, $false, (New-Object System.Text.UTF8Encoding $false))
try {
  while (-not $done -and ((Get-Date) - $start).TotalSeconds -lt $Seconds) {
    $chunk = $sp.ReadExisting()
    if ($chunk) {
      $writer.Write($chunk); $writer.Flush()
      [void]$text.Append($chunk)
      Write-Host -NoNewline $chunk
      $t = $text.ToString()
      if ($sem) {
        if ($t -match 'sem_campaign: error counters[^\n]*\n' -or $t -match 'FAIL sem') { $done = $true }
      } else {
        if ($t -match 'periph_test: FAILED') { $done = $true }
        if ($t -match 'periph_test: ALL PASS' -and $t -match '\ntick 3\r?\n') { $done = $true }
      }
    } else {
      Start-Sleep -Milliseconds 50
    }
    if ($job -and $job.State -ne 'Running') {
      $msg = Receive-Job $job
      Remove-Job $job; $job = $null
      if ($msg -notmatch 'EXIT:0\s*$') {
        Write-Output "`nProgramming failed:`n$msg"
        break
      }
      Write-Output "`n[programmed; waiting for the test]"
    }
  }
} finally {
  $writer.Close()
  $sp.Close()
  if ($job) { Stop-Job $job; Remove-Job $job }
}
if (-not $done) { Write-Output "`nStopped after $Seconds s without the end of the test (see the log)." }

$mode = if ($sem) { 'sem' } else { 'periph' }
python (Join-Path $repo 'util\check_board_log.py') $mode $log --dir $Dir

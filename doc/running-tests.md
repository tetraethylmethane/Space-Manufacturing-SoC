# How to run every test

Step-by-step instructions for running every test of the SoC. The board
tests come first, because they need the hardware. The simulation tests follow;
CI already runs most of them on every push.

The commands assume the repo is at `C:\work\space-am-soc`. What each test
checks is described in [testing.md](testing.md); results are recorded in
[results/README.md](../results/README.md).

---

## 0. Setup

### Windows: PowerShell

```powershell
cd C:\work\space-am-soc
```

You need Vivado 2025.1 (`C:\Xilinx\2025.1`) to program the board, and a
serial terminal such as PuTTY for the UART.

### WSL: for the simulation tests

Open Ubuntu, then:

```bash
cd /mnt/c/work/space-am-soc
export PATH=$HOME/tools/rv32/bin:$HOME/.local/bin:$PATH
```

Run the `export` line in every new WSL terminal. Without it the compiler,
FuseSoC and `nm` are not found.

### The board

1. Connect the Boolean Board over USB and turn on its power switch.
2. In Device Manager, under *Ports (COM & LPT)*, find its COM port.
3. In PuTTY choose *Serial*, enter that COM port, set the speed to **115200**,
   and open it. Keep it open while you program the board; the output starts
   when you press reset.
4. **SPI loopback jumper.** Use the long connector on the left edge, the one
   marked J1 on the silkscreen. It is not the "(J1)" under BTN3, which is a pin
   name. On the row that holds header pins 1–15, count up from the bottom:
   1–4 are PMODA, **5 and 6 are GND and 3V3**, and 7, 8 and 9 are SCK, MOSI
   and MISO.
   - Put a jumper across **positions 8 and 9**.
   - Keep clear of 5 and 6.
   - The I²C pins on the other row need nothing.

---

## 1. Board: peripheral test on each configuration

Every bitstream is already built, so you only program and read. There is one
folder per configuration:

| Order | Folder | Configuration | Clock |
|---|---|---|---|
| 1 | `build_dram_board_c0_50` | C0 baseline | 50 MHz |
| 2 | `build_dram_board_c1_40` | C1 ECC and scrubber | 40 MHz |
| 3 | `build_dram_board_c2_40` | C2 hardened PC, shadow CSRs, voters | 40 MHz |
| 4 | `build_dram_board_c3_40` | C3 lockstep (`SecureIbex`) | 40 MHz |
| 5 | `build_dram_board_c4_35` | C4 triplicated core | 35 MHz |

Do not use `build_dram_board_c4_40`; that build misses timing.

**With the script (recommended).** Close PuTTY, then for each folder:

```powershell
.\util\board_run.ps1 -Dir build_dram_board_c2_40 -Port COM5
```

with your board's COM port. It opens the port, programs the board, saves
everything the board prints to `results/board/<folder>_<date>.log`, stops
when the test has finished (or after 4 minutes), and checks the log with
`util/check_board_log.py`. The check ends with `RESULT: PASS` or names what
failed. Three checks need your eyes and are listed under *check by eye*:
tick them on the checklist below. If the board was already programmed,
add `-NoProgram` and press reset when the script says so.

Send the five logs from `results/board/` and the filled checklist.

**By hand, with PuTTY.** For each folder:

1. Program the board, changing the folder name each time:

   ```powershell
   .\util\build_boolean.ps1 -Program -Dir build_dram_board_c0_50
   ```

   Programming takes about a minute. If it says no device was found, check
   the USB cable and the power switch, then run it again.
2. In PuTTY, clear the screen and press the board's reset button.
3. Wait for `periph_test: ALL PASS`. This takes about 20 seconds, including
   three restarts the test makes on purpose.
4. Save the whole PuTTY log. Either copy it, or turn on *Session → Logging*
   before you press reset. Name it after the folder, for example
   `board_c0_50.log`.

### What you should see

In this order:

```text
periph_test: start
PASS timer
PASS spi
PASS i2c
xadc: ... (die temperature, three supplies, pot voltage)
PASS xadc
PASS motion
tguard: status ...
PASS tguard
PASS watchdog
PASS qspi
SKIP camera: no OV7670 on SCCB      (PASS camera if a camera is fitted)
PASS errcnt
PASS dram
SKIP ecc / SKIP ecc_dram            (C0 only; C1-C4 print PASS ecc and PASS ecc_dram)
PASS sem
syswdt: kicks stop, expect a reset
... restarted by the system watchdog, cause 1
... cause 2
EXCEPTION!!! ... cause 4
PASS syswdt
periph_test: ALL PASS
tick 1
tick 2
...
```

Also check:

- **LED 4** toggles once a second, in step with `tick`.
- Both **RGB LEDs** fade, in opposite directions. This is the PWM check on the
  board, because the PWM measurement itself only runs in simulation.
- **XADC line:** the die temperature is between 10 and 85 °C, VCCINT and
  VCCBRAM are about 1,000 mV, and VCCAUX is about 1,800 mV (all ±5 %). Turn
  the knob next to the power switch: the VP/VN reading moves between 0 and
  about 1,000 mV.
- **`tguard` line:** the bed and chamber channels trip (status bits 8 and 9),
  which is correct with nothing on VAUX0 and VAUX8. The die channel must not
  trip.
- **QSPI line:** it prints the flash ID, the first word and CR1. If CR1 bit 1
  (QUAD) is clear, it skips the quad read and says so. That is not a failure.

### Checklist

Fill one row per configuration. Most of it is in the script's output; the
last three columns are by eye.

| Item | C0 | C1 | C2 | C3 | C4 |
|---|---|---|---|---|---|
| Date and bitstream folder | | | | | |
| `RESULT: PASS` from the script | | | | | |
| `PASS ecc` and `PASS ecc_dram` (C0: `SKIP`) | | | | | |
| Restarts with causes 1, 2 and 4 | | | | | |
| XADC: die °C, VCCINT, VCCAUX, VCCBRAM (mV) | | | | | |
| `tguard` status (bits 8 and 9 set, die clear) | | | | | |
| QSPI: QUAD set or skipped | | | | | |
| LED 4 toggles once a second | | | | | |
| RGB LEDs fade in opposite directions | | | | | |
| Knob moves VP/VN between 0 and about 1,000 mV | | | | | |
| Anything unexpected (last line if it stopped) | | | | | |

### If something fails

| Line | Likely cause |
|---|---|
| `FAIL spi: no byte back` or wrong bytes | The jumper is missing or on the wrong positions (it must be 8–9) |
| `FAIL i2c` | SDA or SCL is held low; check that nothing is plugged into the I²C row |
| `FAIL xadc` | A supply is out of range: note the numbers |
| `FAIL sem` | The SEM controller did not reach observation within 5 s: note the line |
| Nothing at all | Wrong COM port, wrong speed (it must be 115200), or reset not pressed after programming |
| It stops part-way | Note the last line printed |

Any `FAIL` line names the block and the reason. Keep the whole log either
way.

---

## 2. Board: SEM configuration-memory fault injection

This injects 200 bit flips into the FPGA's own configuration memory and
records whether the SEM controller repairs each one. The jumper does not
matter for this test.

With the script, PuTTY closed:

```powershell
.\util\board_run.ps1 -Dir build_dram_board_sem -Port COM5
```

It programs the board, records the log in `results/board/`, stops after the
summary (or after 15 minutes), and checks it: the counts, a 95 % interval
for the correction rate and the correction latency. It also writes every
injection to a CSV next to the log. Send the log and the CSV.

By hand:

1. Program the board:

   ```powershell
   .\util\build_boolean.ps1 -Program -Dir build_dram_board_sem
   ```
2. Turn on PuTTY logging (*Session → Logging → All session output*), then
   press reset.
3. Wait for the summary. The run takes a few minutes.

### What you should see

```text
sem_campaign: observing, heartbeats <n>
MF ... SN ... SC ... FC ... FS ...       (the controller's status report)
sem_campaign: MF <hex>
SEM 0 <frame address, hex> <word> <bit> corrected <clocks>
SEM 1 ... none
...
sem_campaign: injected 200, corrected <n>, uncorrectable <n>, not seen <n>, application wrong <n>
sem_campaign: error counters: SEM corrections <n>, SEM uncorrectable <n>
```

- Each injection ends in one of three ways:
  - **`corrected <clocks>`**: found and repaired. The clocks are the
    correction latency, accurate to about 1,000. Most lines should be this.
  - **`none`**: not seen within half a second. This is possible for frames
    the controller does not scan.
  - **`uncorrectable`**: this should be rare.
- **`app`** after a line means the check computation gave a wrong answer
  meanwhile.
- If the run stops early, an injection hit the processor or the SEM
  controller itself. Note the last line, then press reset to run again.

Keep the whole log. It is the board half of the fault-injection results.

---

## 3. Simulation tests (WSL)

CI runs sections 3.1, 3.2, 3.5 and 3.10 on every push, so they only need running
locally after a change. The rest are slow and run by hand.

### 3.1 Block testbenches (about 1 minute)

```bash
bash util/run_block_tests.sh            # all 16 blocks
bash util/run_block_tests.sh spi        # one block
```

Each block prints `PASS tb_<block>`.

### 3.2 Peripheral test in simulation (about 5 minutes the first time)

```bash
bash util/build_sw.sh && bash util/build_sim.sh
bash util/run_sim.sh sw/c/build/tests/periph_test_sim 300
```

`~/space-am-soc-sim/run/uart0.log` ends with `periph_test: ALL PASS`. Here
PWM is measured, the camera runs against a model, and SEM prints `SKIP`.

### 3.3 Peripheral test on every configuration (C0–C4)

This builds one simulator per configuration. Each build takes 10–20 minutes.

```bash
for c in 0 1 2 3 4; do
  fusesoc --cores-root=. run --build-root=$HOME/space-am-soc-c$c --target=sim_fi \
    --tool=verilator --setup --build lowrisc:ibex:demo_system --HardenConfig=$c
done
```

Then run `periph_test_sim` on each. Every one must reach `ALL PASS`; C1–C4
print `PASS ecc` and `PASS ecc_dram`.

### 3.4 Program reload (about 2 minutes)

```bash
bash util/run_reload_test.sh
```

It ends with `PASS reload`. The program damages its own RAM image, the
watchdog resets the SoC, and the loader restores the image from flash.

### 3.5 Inspection model: bit-exact check (about 1 minute)

```bash
python3 util/inspect_ref.py check --seeds 4
```

It ends with `ALL PASS`: the C kernels match the Python reference bit for bit.

### 3.6 Inspection model: benchmark (about 9 minutes)

```bash
bash util/run_inspect_bench.sh                                          # C0
bash util/run_inspect_bench.sh $HOME/space-am-soc-c1/sim_fi-verilator/Vtop_verilator   # C1
```

It ends with `INSPECT: PASS`, followed by cycles per MAC. Expect about 13.6
cycles per MAC for a patch and 17.8 for the global network.

### 3.7 SEM campaign against the controller model (about 10 minutes)

```bash
$HOME/space-am-soc-c0/sim_fi-verilator/Vtop_verilator \
  --meminit=ram,sw/c/build/tests/sem_campaign +sem_model=1 --term-after-cycles=20000000
```

Every injection should read `corrected`, at about 3,700 clocks each. This
checks the firmware, not the real controller; section 2 tests the real one.

### 3.8 Fault-injection campaigns (hours; run overnight)

There is one campaign per configuration: 300 faults per target, the same
faults for each configuration.

```bash
for c in 0 1 2 3 4; do
  python3 util/fault_campaign.py \
    --sim $HOME/space-am-soc-c$c/sim_fi-verilator/Vtop_verilator \
    --label C$c --runs 300 --seed 1 --out results/fault_injection/fi_C$c.csv
done
```

The expected silent totals are C0 287, C1 74, C2 68, C3 0 and C4 0. For the
inspection model:

```bash
python3 util/inspect_fi.py --runs 1000            # software injector, minutes
```

The RTL campaign on the model workload (`fi_inspect_hooks`) is in
`doc/testing.md`, under *Fault injection*.

### 3.9 Compliance (RISCOF)

`riscv-arch-test` under RISCOF, 92 of 92 against Sail. This needs Sail
installed; the steps are in the repo README. It is not in CI.

### 3.10 Printer in the loop (about 15 minutes to build, 40 seconds to run)

The firmware runs against a simulated printer (`dv/verilator/printer_model.sv`):
motors, endstops, heaters, thermocouples, thermistors and the layer camera.

```bash
bash util/build_sw.sh && bash util/build_printer_sim.sh
bash util/run_printer_sil.sh
```

It ends with `run_printer_sil: PASS`. The firmware homes, heats to 200, 60
and 35 °C, prints a 2 mm L, and checks the camera image of it; the model then
prints where the printer really is (`printer:` lines) and the script checks
the two agree.

To see the firmware react to a printer fault, add one by name, for example:

```bash
bash util/run_printer_sil.sh "" +printer_fault=tc0_open +printer_fault_at=3000000
```

This one is expected to fail: the firmware reports the open thermocouple and
turns the heaters off. The fault names are listed in `doc/testing.md`, under
*Printer in the loop*. The trace of each run (position, temperatures, heater
duty) is in `~/space-am-soc-printer/run/printer_trace.csv`.

### 3.11 Printer firmware on a print job (about 8 minutes)

The real firmware (`sw/c/printer`) runs a four-layer job
(`sw/c/printer/jobs/sil_job.gcode`) against the same printer model, with the
host link replaced by the compiled-in job. It uses the simulator from 3.10.

```bash
bash util/build_sw.sh
bash util/run_printer_job.sh
```

It ends with `run_printer_job: PASS`. The log shows each job line (`> G1 ...`),
the firmware's answer (`ok` or `error: ...`) and its telemetry. Check the four
`L` records: one per layer, each `good,continue`, with the coverage near
100 %, no stray pixels and 100 % of the path risen. The model's lines at the end say where the
printer really is.

With a printer fault the script prints what the firmware did instead of
checking a clean print, for example:

```bash
bash util/run_printer_job.sh "" +printer_fault=under_extrusion
bash util/run_printer_job.sh "" +printer_fault=x_skip +printer_fault_at=11000000
```

The expected reactions are in `doc/testing.md`, under *Printer firmware*.

The G-code parser also has a host test, which takes a second:

```bash
gcc -Wall -Werror -I sw/c/printer sw/c/printer/gcode.c sw/c/printer/test/gcode_test.c && ./a.out
```

Lowering a set point has its own job (`sw/c/printer/jobs/step_job.gcode`,
about a minute): the hot end heats to 220 °C and is lowered to 200 °C.

```bash
bash util/run_printer_step.sh
```

It ends with `run_printer_step: PASS` when lowering the set point raised no
fault and the hot end did not dip below 200 °C by more than 1 °C
(`MAX_DIP_C`); it prints the dip it measured from `printer_trace.csv`.

### 3.12 Sending a job to the real printer

On the board, the firmware (`printer` image, built by `util/build_sw.sh`)
takes the job from the laptop over the UART. `util/printer_host.py` sends a
G-code file one line at a time, waiting for each `ok`, and logs the
telemetry. It needs pyserial (`pip install pyserial`). Close PuTTY first:
only one program can hold the COM port.

```bash
python util/printer_host.py COM5 sw/c/printer/jobs/sil_job.gcode
```

Press reset on the board when it says so; it waits for the firmware's `start`
line. It prints each layer's verdict and any fault as they come, and writes
`session.log` (every line both ways) and one CSV per record type (`T.csv`,
`L.csv`, `F.csv`, ...) to `logs/<job>-<time>/`.

| What happens | What the host does |
|---|---|
| The inspection pauses the print | Asks: resume (`M24`) or stop (`M112`); `--on-pause resume` or `stop` answers without asking |
| Any other `error:` answer | Stops the job and sends `M112` (`--keep-going` carries on, except after `halted`) |
| Nothing from the chip for 10 s (`--silence`) | Stops: the T record comes every second, so the chip is not running |
| Ctrl-C | Sends `M112`. The firmware reads it after the line it is on, which can be a long move or a heat-up: the stop button on the printer is the immediate stop |

Its own test runs against a stand-in for the firmware, in a second:

```bash
python util/test_printer_host.py
```

For the first print, check homing and motion alone first, with a job that
has no heater commands and no `E` words (the firmware refuses to extrude
cold, so a cold job with `E` moves stops at the first one). Then add the
bed, then the hot end.

---

## 4. Recording the results

| Test | Keep |
|---|---|
| Board: periph_test on C0, C1, C2, C3, C4 | The five logs in `results/board/` and the checklist (section 1) |
| Board: SEM campaign | The log and its CSV in `results/board/` |
| Anything that failed | The log, and the folder or command that produced it |

Board results are summarised in `results/README.md`, with the date and the
bitstream folder each came from.

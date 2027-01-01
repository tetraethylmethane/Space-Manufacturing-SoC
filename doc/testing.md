# Testing

Each peripheral is tested at three levels: on its own, inside the whole system
in simulation, and on the board. The first two run in CI on every push.
For step-by-step instructions to run each test, see
[running-tests.md](running-tests.md).

## 1. Block testbenches

`dv/blocks/tb_<block>.sv` drives one block directly through the frozen bus
(`bus_tasks.svh` checks that every access gets `rvalid` one cycle later).
Each testbench checks itself and prints `PASS tb_<block>` or the failures.

```bash
bash util/run_block_tests.sh          # all blocks
bash util/run_block_tests.sh spi      # one block
```

Needs Verilator 5 (uses `--binary --timing`). Takes about a minute.

The PWM, motion, heater watchdog, thermal interlock and system watchdog
testbenches run a second time with the voted state registers of C2 and C3
(the safety blocks' also in C4) (`pwm_tmr`, `motion_tmr`, `watchdog_tmr`, `tguard_tmr`, `syswdt_tmr`, built
with `-GTmr=1`). The same checks run while `dv/blocks/tmr_upset.svh` flips a
random bit of a random copy of the block's state, on average every few tens
of clocks: every check must still pass, the block's mismatch output must
rise within the clock of each flip and fall on the next. With the vote
removed (output taken from one copy) every one of these runs fails.

| Block | What is checked |
|---|---|
| Timer | `mtime` counts one per cycle; register read-back and byte writes; the interrupt fires when `mtime` reaches `mtimecmp`, stays set until `mtimecmp` is written, and respects the high word; carry into `mtimeh`; `err` on unmapped offsets |
| PWM | All 12 channels: high time and period exact over a long window, for 0 %, 25 %, 50 %, full and over-range widths, `max = 0` (off) and periods from 2 to 256 cycles; channels independent; upper bits ignored; a prescaled channel's period exact (40 clocks), a relay-rate channel (19,531 clocks per tick) exact to the clock, and prescaler writes not aliasing channel 0 |
| SPI | Idle levels (mode 0); SCK at 4 clocks per bit; MSB first; MOSI never changes on a rising SCK edge; 200-byte burst through the FIFO arrives intact and in order; TX full and empty flags; loopback read-back through the RX register; DIV 6 gives exactly 12 clocks per bit with the same checks; DIV 0 reads back as 1; chip selects reset high and reach the pins |
| Motion | Pin timing on every step (STEP width, DIR never moving while STEP is high, DIR setup before the next step); constant speed and acceleration exact to the clock; the minimum interval enforced; segments joining with no gap, including a change of direction; two axes started together stepping on the same clock; queue full, overflow and abort; the endstop stopping an axis and emptying its queue, moving away allowed and moving towards it again refused; DIR inversion; in CoreXY mode, the X and Y endstops stopping both motors together when homing, a move along the wall (even with the motors a few clocks apart) and a move away allowed, a move back stopped where homing stopped, a one-motor diagonal into the endstop stopped |
| XADC | Against a DRP model (`xadc_model.sv`): every register holds the model's value after a pass and follows changes; with aux channels 0 and 2 enabled, they read the model and others read 0; the pass counter runs at the expected rate; only status registers are read over DRP, one read at a time; writes ignored, unused offsets read 0 |
| I²C | Against two target models on one bus (`i2c_target.sv`, EEPROM-like, one of them stretching the clock): reset rate 100 kHz or slower; SCL period, high and low phases; SDA setup before SCL rises and no change as SCL falls; START, repeated START and STOP seen on the wires; multi-byte write and read-back; NACK reported for an empty address and cleared by the next command; clock stretching waited out; commands while busy dropped; a device holding SCL low makes the controller give up after TIMEOUT clocks, release both lines and flag it, and the next command works; TIMEOUT 0 waits indefinitely; stretching honoured at PRESCALE 1 |
| QSPI | Against an S25FL128S model (`qspi_flash_model.sv`) that starts with QUAD clear: on every clock, no bus contention, SCK low when CS falls, DQ0 steady while SCK is high, SCK high for exactly DIV + 1 clocks; eight wake clocks with CS high after reset; flash ID; fast and plain reads at DIV 0–3 with partial last words; a quad read before QUAD is set returns the pull-ups; write enable and write registers set QUAD; quad reads across the top of the address space; with nobody reading, the FIFO fills, SCK stops low with CS low and no byte is lost; registers and START locked while busy; ABORT; underflow; 300 random transfers |
| Camera | Against an OV7670 model (`ov7670_model.sv`): XCLK at a quarter of the clock and off on request; every pixel of a 320 × 240 frame; both byte orders; cropping to a smaller WIDTH and HEIGHT; a short line and a short frame flagged; a camera clock unrelated to the system clock at 6.1, 10.9 and 11.9 MHz PCLK; a frame larger than the buffer flagged and its first 76,800 pixels kept; timeout with no camera clock; ABORT; frame buffer writes and reads past the end return `err` |
| Thermal interlock | Against a reference model, on every clock: ALLOW and each channel's trip. Guarded heaters off until armed, readings recorded but never tripping while disarmed; FILTER, STALE, LO and HI locked once armed; FILTER − 1 bad samples then a good one do not trip, FILTER do; high and low sides; a trip blocks only that channel's heaters, the die channel blocks all; samples from other XADC registers ignored; a clear is refused while the reading is out of range or stale and with a wrong key; a stale channel trips while the others are sampled; 20,000 random samples, gaps and clears |
| System watchdog | Disabled: no timeout and bad kicks ignored; a fault resets the SoC even when disabled; every reset holds the SoC for exactly 16 clocks; TIMEOUT and ENABLE locked once enabled; the timeout reset starts exactly TIMEOUT + 1 clocks after the last kick; a bad kick resets on the next clock; still enabled after its own reset; writes and faults during a reset neither start another nor stretch it; CAUSE for each reason and its clear; an instance built without fault reset ignores faults; RESET resets at once with the key only, enabled or not; the resync deadline fires exactly RESYNC + 1 clocks after the request, enabled or not, is not restarted by a second request, is cleared by any reset, and is locked once enabled; a software reset before the deadline leaves no second reset; a quiet window ends a streak; a lasting mismatch gives exactly three resets and then none; firmware can turn resync off; 400 random kicks, bad kicks, faults and missed deadlines |
| Error counters | Against a model, on every clock: each count. One count per rising edge, so a held input counts once; inputs one clock apart count separately; writes to counters and a wrong key change nothing; the key clears every count; an event in the same clock as the clear is kept; 4-bit counters saturate; 30,000 clocks of random inputs and reads |
| ECC RAM | A 256-word RAM (`tb_ramecc`), and again 768 words in three banks of 256 as the data RAM is built (`tb_ramecc_banked`), against a model that tracks each word's value and which stored bits are flipped: the power-on pass encodes whatever the RAM holds and holds the bus meanwhile; reads, full writes and every byte mask; single flips in data or check bits corrected on both ports, with the check bits passed on corrected too; a partial store onto a flipped word merges with the corrected word; double flips give an error on reads and fetches, a partial store onto one is refused, a full store repairs it; the scrubber fixes every single-flip word within a pass, including with the bus busy half the time (the banked run found a word skipped when its write-back was blocked with INTERVAL 0), leaves double flips alone, yields to the bus and follows INTERVAL; the injection hook; LOCK; back-to-back requests with the hold clock after each partial store; 40,000 random operations with flips appearing at random |
| Program reload | The real QSPI streamer and flash model, with images laid over the flash contents: no reload at power-on or while disabled; no image, too large and empty refused without writing; a good image written word for word, counted, CRC reported; a bad CRC flagged; a full-size image at another flash offset; busy from the reset until the image is in; LOCK |
| SEM interface | The testbench plays the controller: status pins mirrored; corrections, uncorrectable errors and heartbeats counted once per edge; an injection command goes out with a one-clock strobe, only with the key; monitor bytes both ways in order, dropped when full; 20,000 random transfers |
| Watchdog | Heaters held off at reset and while disabled, whatever is written; heater enable equals "enabled and not expired" on every clock; ENABLE and TIMEOUT locked once enabled; kicks every 100 clocks keep it armed; without kicks it expires exactly TIMEOUT + 1 clocks after the last one; a kick does not re-arm it, a wrong clear value does not, the key does; a wrong kick expires it on the next clock; the expiry count, counting once per expiry and saturating |

## 2. Peripheral test in simulation

`sw/c/tests/periph_test` exercises the same blocks through the core, with
interrupts and the real drivers. The Verilator top level loops SPI MOSI back to
MISO, feeds PWM channels 0–7 into the GPIO inputs so the firmware can
measure them, feeds heater channel 11 into GPIO input 8, puts the I²C
target model at address 0x50, connects the flash model (QUAD set) and an
OV7670 model sending 32 × 8 frames, and replaces the
XADC (which Verilator cannot simulate) with the same model as its block test.

```bash
bash util/build_sw.sh && bash util/build_sim.sh
bash util/run_sim.sh sw/c/build/tests/periph_test_sim 300
```

The UART log (`~/space-am-soc-sim/run/uart0.log`) ends with
`periph_test: ALL PASS`.

| Block | What is checked |
|---|---|
| Timer | `mtime` and `mcycle` agree; ten timer interrupts 5,000 cycles apart (±50); `mcause` correct; no interrupt while masked, and the pending one is taken when unmasked |
| PWM | Duty cycle of channels 0–7 measured by sampling the GPIO inputs, within 2 %, with one channel slowed tenfold by its prescaler |
| SPI | Bytes 0–255 sent and read back over the loopback; again at DIV 6, which must be slower; chip-select register |
| Motion | 200 steps at 1,000 clocks take 200,000 clocks (±1 %); coordinated moves on all four axes, with dwell, acceleration and direction change, end at the right positions; a full queue refuses the next segment; the X endstop (GPIO 15 in simulation) stops a move after the expected number of steps |
| XADC | Readings converted by the driver match the model's 45.0 °C, 1.00 V, 1.80 V, 1.00 V and 0.25 V on VP/VN |
| I²C | At 400 kHz: an empty address gets NACK; four bytes written to 0x50 and read back with a repeated START; the next byte still holds the model's fill pattern |
| Thermal interlock | Heaters blocked until armed; the die reading arrives through xadc_host (45 °C from the model); windows and FILTER locked once armed; the bed and chamber channels, which are not sampled in simulation, trip as stale and refuse a clear; the die channel stays clear and its heater is allowed |
| Watchdog | A heater channel set fully on stays off until the watchdog is enabled; enable and timeout cannot be undone; regular kicks keep it armed; it expires once kicks stop, and the heater goes off; a kick does not re-arm it, the clear key does; a wrong kick value trips it at once. The board build checks the registers only |
| QSPI | Flash ID; 256 bytes by fast read at two clock rates match each other and the model; a quad read matches them and its time is printed (about 2,300 cycles) |
| Camera | A 32 × 8 frame captured cleanly, every pixel matching the model's pattern |
| Error counters | Heater watchdog expiries (2) and interlock trips counted; a load from an unmapped address and a store to the frame buffer each raise an access fault and count one bus error; no Ibex alert; a clear without the key ignored |
| Data RAM | `.data`, `.bss` and the stack are there, so the whole test runs from it. Words either side of each bank boundary are distinct; a load at 48 KiB, a store at 64 KiB (which would alias the first word) and a load at the top of the window each raise an access fault and count a bus error, and the store does not reach the RAM |
| ECC | Hardened builds only (`SKIP ecc` in the baseline). Run for each RAM: `ecc` on words in the instruction RAM (section `.iram_bss`) through its scrubber, `ecc_dram` on words in the data RAM through its own. With the injection hook: a single flipped data bit read back corrected and counted, in the scrubber and in the error counters; a byte store onto it merges; a flipped check bit fixed by the scrubber; a double flip gives a load access fault and is counted, and a full store repairs the word |
| SEM | Board only (`SKIP sem` in simulation): the controller reaches observation within 5 s, its heartbeat runs, no uncorrectable error |
| System watchdog | Runs last. It times out and resets the SoC; the program restarts and finds CAUSE = timeout, one reset, the interlock and heater watchdog reset, the error counts kept, the watchdog still enabled; then a bad kick resets it again and CAUSE = bad kick, with the resync deadline idle at its reset value; then an illegal instruction, and the default exception handler resets the SoC, CAUSE = software |

## 3. On the board

Build the bitstream with the peripheral test in RAM instead of hello-world:

```bash
bash util/build_sw.sh
bash util/setup_synth_boolean.sh sw/c/build/tests/periph_test.vmem   # WSL
```
```powershell
.\util\build_boolean.ps1 -Program                                    # Windows
```

Pins follow the pin plan in [chip-printer-spec.md](chip-printer-spec.md),
section 8. The SPI loopback uses the long connector on the left edge of the
board (silkscreen J1; not the "(J1)" under BTN3, which is an FPGA pin name).
On the row that holds header pins 1–15, count up from the bottom end:
positions 1–4 are PMODA signals, 5 and 6 are GND and 3V3, and 7, 8 and 9 are
SPI SCK, MOSI and MISO. Put a jumper across positions 8 and 9 (MOSI to MISO).
Keep clear of 5 and 6. I²C is on the other row (positions 3 and 4 from the
bottom) and needs nothing. Then open the UART at 115,200 baud and press
reset. Expected:

- `PASS timer`, `PASS spi`, `PASS i2c`, `PASS xadc`, `PASS motion`, a
  `tguard: status` line, `PASS tguard`, `PASS watchdog` and `PASS qspi`, then
  `SKIP camera` if no camera is fitted, then `PASS errcnt`, `SKIP ecc` (the
  baseline has no RAM ECC) and `PASS sem`; then
  `syswdt: kicks stop, expect a reset`, the board restarts three times by
  itself (`restarted by the system watchdog, cause 1`, then `cause 2`, then
  an `EXCEPTION!!!` report and `cause 4`), and `PASS syswdt`, then
  `periph_test: ALL PASS`. Motion needs no motors: it checks timing and
  positions through the registers. STEP/DIR are on PMODD if you want to see
  them on a scope.
  Without the jumper, SPI fails with "no byte back" or wrong bytes. With no
  device connected, I²C only checks that an empty address gets no ACK; that
  fails if either line is stuck low. The XADC line prints the die temperature
  and the three supplies, which must be within the Spartan-7 ranges (1.0 V and
  1.8 V, ±5 %; 10–85 °C), plus the potentiometer voltage on VP/VN: turn the
  knob next to the power switch and it changes between 0 and 1,000 mV.
  The QSPI test reads the on-board flash: the ID must be the S25FL128S's,
  and two reads at different speeds must agree. It prints the first word and
  CR1. If CR1 bit 1 (QUAD) is set it also checks a quad read; if not, it says
  so and skips it. With an OV7670 on PMODC, the camera test configures it
  over I²C, captures 320 × 240 and prints the mean grey level.
  The `tguard` line shows the interlock's status and raw readings: with
  nothing on VAUX0 and VAUX8 the bed and chamber channels read near 0 and
  trip (status bits 8 and 9), which is correct; the die channel must not.
- `tick 1`, `tick 2`, … once a second, with LED 4 toggling on each tick.
- Both RGB LEDs fading, in opposite directions.

The PWM measurement is skipped on the board because the GPIO inputs are the
switches there.

### Board builds

`util/board_build.tcl` builds a bitstream from a FuseSoC project, and
`util/build_boolean.ps1 -Program -Dir <folder>` programs it. Built so far:

| Folder | Build | Program |
|---|---|---|
| `build_dram_board_c0_50` | C0, 50 MHz | `periph_test` |
| `build_dram_board_c1_40` | C1, 40 MHz | `periph_test` built for 40 MHz |
| `build_dram_board_c2_40` | C2, 40 MHz | `periph_test` built for 40 MHz |
| `build_dram_board_c3_40` | C3, 40 MHz | `periph_test` built for 40 MHz |
| `build_dram_board_c4_35` | C4, 35 MHz (Vivado options `nobrampwr perf`) | `periph_test` built for 35 MHz |
| `build_dram_board_sem` | C0, 50 MHz | `sem_campaign` |

All use Vivado's `perf` option and meet timing (24 Dec 2026; figures in
`results/README.md`).

The hardened builds print the same as above except `PASS ecc` in place of
`SKIP ecc`; the UART is still 115,200 baud.

### SEM

`PASS sem` in `periph_test` means the controller reached observation within
5 s and its heartbeat runs. The campaign then injects errors into the
configuration memory through it:

```powershell
.\util\build_boolean.ps1 -Program -Dir build_dram_board_sem
```

Open the UART and press reset. Expected:

- `sem_campaign: observing, heartbeats <n>`, then the controller's status
  report (lines `MF`, `SN`, `SC`, `FC`, `FS`), then `sem_campaign: MF
  <hex>`: the highest linear frame address of the device.
- One line per injection, `SEM <n> <frame> <word> <bit>` and then
  `corrected <clocks>` (found and repaired; clocks from Enter Observation
  to the controller's report, to within about 1,000), `uncorrectable`, or
  `none` (not seen within half a second), plus `app` if the check
  computation gave a wrong answer meanwhile.
- A summary: injected 200, corrected, uncorrectable, not seen, app errors.

Most injected bits should come back `corrected`. `none` is possible for
frames the controller does not scan; `uncorrectable` should be rare. An
injection that hits the processor or the SEM controller itself can stop the
program; note the last line printed. Send the whole log: it is the
board-side half of the fault-injection results.

The campaign also runs in simulation, against a behavioural model of the
controller (`dv/verilator/sem_model.sv`, in the `sim_fi` target, switched on
with `+sem_model=1`). The model initialises, sends heartbeats in
observation, answers the status command, and corrects each injected bit a
fixed 3,000 clocks later. It checks the firmware's command sequence and
parsing, not the controller: on the board the latencies and the
uncorrectable cases come from the real IP.

```bash
Vtop_verilator --meminit=ram,sw/c/build/tests/sem_campaign +sem_model=1 --term-after-cycles=120000000
```

## Hardening configurations

`HardenConfig` (0–4) selects what is hardened; see
`rtl/system/ibex_demo_system.sv` and `results/README.md`. The `sim_fi`
target takes it as a FuseSoC parameter, so each configuration has its own
simulator, and `periph_test_sim` must report ALL PASS on every one:

```bash
for c in 0 1 2 3 4; do
  fusesoc --cores-root=. run --build-root=$HOME/space-am-soc-c$c --target=sim_fi \
    --tool=verilator --setup --build lowrisc:ibex:demo_system --HardenConfig=$c
done
```

## Printer in the loop

`dv/verilator/printer_model.sv` stands in for the printer, so that firmware
can be developed and tested before the machine exists. The firmware sees only
the pins, as on the board. The model is built into its own simulator (the
`sim_printer` target), with the board's heater channels 12–14, heater masks
and XADC inputs; the `sim` target and its loopbacks are unchanged.

| Part | Model |
|---|---|
| Motion | CoreXY (A = X + Y, B = X − Y), 80 steps/mm on A and B, 400 on Z, 93 on E. Endstops at X, Y and Z 0. Counts crashes (2 mm past an endstop, or outside the build volume), steps faster than a motor can follow, or a jump in step rate of more than 5000 steps/s from one step to the next (both lost), steps while a driver is disabled, and extrusion below 170 °C. `+printer_motion_speedup=<n>` raises the stall rate n times, for firmware that runs its moves n times faster |
| Heaters | One thermal node each for the hot end (40 W), bed (100 W) and chamber walls (80 W), driven by the heater pins' duty. Thermal time runs `+printer_speedup` times faster than the clock, so a heat-up takes milliseconds of simulated time; firmware run against it divides its PWM period and control intervals by the same factor. `+printer_t0_hot`, `+printer_t0_bed` and `+printer_t0_chamber` start it hot |
| Thermocouples | Two MAX6675 on SPI CS0 and CS1, with the real word format, the 0.22 s conversion (a read during it restarts it and returns the old value) and the 100 ns SCK timing checked |
| Thermistors | 100 k NTC, B 3950, in a 4.7 k divider from 1.0 V, on VAUX0 (bed) and VAUX8 (chamber) |
| Camera | A top-down 320 × 240 image at 4 px/mm, through the OV7670 model: dark bed, and a 0.4 mm bright bead laid wherever the nozzle moves with extruder steps behind it, brighter for each layer stacked on a pixel (144 for one, +16 a layer, up to 240). Dim unless the LED ring (PWM 15) is on. The carriage hides a 30 mm square around the nozzle (`+printer_head_mm`, half the side, default 15; `printer_sil` sets 0), so firmware must park it before a capture |

The values are the targets of [chip-printer-spec.md](chip-printer-spec.md),
to be replaced by the measured ones ([printer-checklist.md](printer-checklist.md)).
Faults are injected by name with `+printer_fault=<name>` from cycle
`+printer_fault_at=<n>`: `hotend_heater_open`, `hotend_runaway`, `tc0_open`,
`tc1_drift`, `bed_ntc_open`, `bed_ntc_short`, `x_endstop_wire`, `x_skip`
(lost steps on motor A: a layer shift) and `under_extrusion` (a thinner
bead). `+printer_trace=<file>` writes position, temperatures and heater duty
as CSV.

```bash
bash util/build_sw.sh && bash util/build_printer_sim.sh
bash util/run_printer_sil.sh                                   # about 40 s
bash util/run_printer_sil.sh "" +printer_fault=tc0_open +printer_fault_at=3000000
```

`sw/c/tests/printer_sil` homes Z, X and Y on the hardware endstop stop (X
and Y in the motion block's CoreXY mode), heats the hot end, bed and chamber
to 200, 60 and 35 °C under PI control and holds them within 3 °C, prints a
2 mm L with extrusion, then captures the layer with the LED ring on and
checks there is bead at the L and nowhere else. The script passes when the
firmware reports `PRINTER_SIL: PASS` and the model agrees: X and Y within
0.05 mm of 2 mm (they home one step past the endstop), Z 0.2 mm, and no
crash, lost step, cold extrusion or SPI timing error. CI runs it.

Writing the test found four faults that the printer would have shown: the
8-bit PWM wraps a duty of 256 to 0, so "full on" was off (see `pwm.h`); MAX6675
reads on a fixed 4 Hz schedule could keep landing inside a conversion and
return the same stale value while the heater ran away; the PI integral
switched off too early and the hot end settled 16 °C short; and the motion
block's endstops stopped only their own motor, which is wrong for X and Y on
a CoreXY frame (the CoreXY mode fixes it). Temperatures in the model are
time-scaled, so it checks the control logic, not the heater gains.

Of the faults, `tc0_open` and the other sensor faults are caught by the
firmware, which turns the heaters off; `under_extrusion` is caught by the
camera check (8 bead pixels at the L instead of 24). `x_skip` is not: the
steppers run open loop, so the firmware cannot see lost steps, and a 0.2 mm
shift on a 2 mm test print stays inside the camera check. The script fails
that run on the model's position. Catching layer shifts is the job of the
layer inspection, on the layers that follow: the printer firmware (below)
does.

## Printer firmware

`sw/c/printer` is the printer firmware (see
[chip-printer-spec.md](chip-printer-spec.md), section 4.1). Built as
`printer_job_sil`, it runs the four-layer job in
`sw/c/printer/jobs/sil_job.gcode` against the printer model, answering each
line as it would the host, with the moves run ten times faster
(`+printer_motion_speedup=10`).

```bash
bash util/build_sw.sh && bash util/build_printer_sim.sh
bash util/run_printer_job.sh                                   # about 8 minutes
bash util/run_printer_job.sh "" +printer_fault=under_extrusion
bash util/run_printer_job.sh "" +printer_fault=x_skip +printer_fault_at=11000000
```

The clean run passes when every layer is inspected and judged good, no `F`
record or `error` answer appears, and the model puts the head where the job
left it with nothing lost. CI runs it, with the parser's host test
(`sw/c/printer/test/gcode_test.c`).

`printer_step_sil` runs `jobs/step_job.gcode`: the hot end heats to 220 °C
and is lowered to 200 °C (`bash util/run_printer_step.sh`, about a minute).
It passes when no fault is raised and the temperature does not dip below the
new set point by more than 1 °C. Before the ramp (29 Dec 2026) the firmware
halted here with `over_temp`, because the runaway limit moved to the new set
point at once; now the hot end settles 0.7 °C above 200 °C and never goes
below it. CI runs it.

`printer_motor_sil` runs `jobs/motor_job.gcode`, the sequence of the motor
vacuum test ([test-plan-motor-vacuum.md](test-plan-motor-vacuum.md)),
shortened, against the model set up as the one-motor rig (`+printer_rig`:
the Y and Z endstops read triggered). Run it with
`bash util/run_printer_motor.sh`. It passes when the job runs with no fault
and every homing of X after the first reports, in its H record, the endstop
within one step of where the firmware expected it. With
`bash util/run_printer_motor.sh "" +printer_fault=x_skip` the H records show
the steps motor A lost, and the check fails, as it should. CI runs the clean
case. The host side of the test, `util/motor_vacuum_test.py`, is tested
against a stand-in for the firmware with a simulated clock
(`python3 util/test_motor_vacuum.py`).

Results (28 Dec 2026, with acceleration and the height check):

| Run | What the firmware did |
|---|---|
| Clean | Four layers parked, captured and judged good: 101–103 % of the expected bead pixels on the path, none elsewhere, the whole path one layer higher each time. 78 M cycles. No planner underrun, nothing lost in the model. Longest time between two runs of the control loops: 33,107 cycles (0.66 ms), against the heater watchdog's 1 s |
| `hotend_heater_open` | Heating without a rise for 30 plant s: `heat_stalled`, every heater off, motion aborted, halted; every later line answered `error: halted` |
| `under_extrusion` | 50–52 % coverage on every layer: flow raised to 110, 120, 130 %, then paused on the fourth defective layer with the head parked (`layer_defect`) |
| `x_skip` from cycle 11 M (during the travel to the part) | Every layer judged a shift and X and Y re-homed; paused on the fourth (`layer_defect`). Layers 2 and 3 fell exactly on the misplaced bead of the layer before, so no new material lay off the path (0 stray pixels), but only 16 % of their path rose while the cells beside it did: the height check. Before it, the firmware judged such a layer good |
| `x_skip` from cycle 20 M (after the travel) | Every layer judged good, at 132 % coverage. The lost steps fall on moves that go out and back, so the square comes out 0.6 mm short on one diagonal but in place; the head ends 0.18 mm off. Within what the check accepts |

Running the firmware found two more faults. The heater watchdog in
simulation had been scaled by the thermal speedup to 10,000 clocks, shorter
than a burst of telemetry, so the firmware halted itself; it is now 2 ms of
clock in simulation (1 s on the board). And the motion block's CoreXY rule
compared the signed coordinate with an unsigned tolerance, so a homing whose
endstop triggered at coordinate 0 ran straight through it: `x_skip`'s second
re-home drove Y 62 mm past its endstop. The compare is now signed, and
`tb_motion` homes across 0. The classical check also first judged material it
had already reported again on every later layer; it now adds it to the
material known to be on the bed.

Moves first ran at constant speed, starting and stopping at full feed. The
planner now runs a trapezoidal profile (spec section 4.1), and the model
loses a step at a jump of more than 5000 steps/s, so the clean run checks
the acceleration too: the old constant-speed travel at 100 mm/s (8000
steps/s) would now lose steps. The motion queues are fed in 2 ms slices;
the run counts a slice that found an axis's queue empty (`planner
underruns`), and the clean run must have none.

## Program reload

`util/run_reload_test.sh [simulator]` puts `reload_test`'s own image in the
simulated flash, and the program damages its RAM image, has the system
watchdog reset the SoC, and checks that the loader put it back. It ends with
`PASS reload`.

## Fault injection

`util/fault_campaign.py` flips one bit per run in the Verilator model while
the core runs `sw/c/tests/fi_workload`, and sorts each run by what happened:
masked, corrected, silent data corruption, alert, watchdog reset, trap,
corrupted report, or hang. Targets are the register file, the ID-stage
instruction register and PC, the workload's data in the data RAM
(`--ram-symbols`), and words of the instruction RAM (`iram`,
`--iram-symbols`). The bit flips on
the falling clock edge, between two loads of the target, so the flop keeps
the wrong value until it next loads. The program's image goes in the
simulated flash (`--no-image` leaves it out), so a fault reset reloads it.
The simulator is the `sim_fi` target, one per configuration (see Hardening
configurations above):

```bash
python3 util/fault_campaign.py --sim $HOME/space-am-soc-c0/sim_fi-verilator/Vtop_verilator   --label C0 --runs 300 --seed 1 --out results/fault_injection/fi_C0.csv
```

Each run is limited to four times the fault-free run in simulated cycles,
enough for a late fault, a watchdog timeout, the reload and a full rerun;
the limit is in cycles so the outcome does not depend on how busy the
machine is. `--recheck` reruns only the rows of an existing CSV that ended
detected but unrecovered, or hung. The same seed gives the same faults, so
two configurations can be compared fault by fault. Results and their limits are in `results/README.md`.

For the inspection model the workload is `fi_inspect` (one patch and the
global network), or `fi_inspect_hooks` with the range check, checksum and
weight CRC on. Their golden run prints the verdict, which adds two
outcomes: `benign` (the result changed, the verdict did not) and `detected`
(a hook caught the fault and the program recovered). Point the targets at
the model's buffers and weights:

```bash
python3 util/fault_campaign.py --sim $SIM --elf sw/c/build/tests/fi_inspect_hooks \
  --label C0-hooks --targets ram,iram,rf --ram-symbols 'buf_p|buf_q|res' \
  --iram-symbols '(pn|gn)[0-9]+_(w|b|m|sh)|(pn|gn)_fc_(w|b)' --runs 100 \
  --out results/fault_injection/fi_inspect_C0_hooks.csv
```

For the printer firmware the workload is `printer_fi`: the firmware built
with the fault-injection protocol, running a one-layer job
(`sw/c/printer/jobs/fi_job.gcode`) against the printer model, which starts
hot. Its result is a CRC over the head position, the FDIR state and the
layer verdicts, and an FDIR fault or layer defect counts as `detected`. Build
the simulator for each configuration, then run the campaign:

```bash
bash util/build_printer_sim.sh 0 fi          # into ~/space-am-soc-fip0
bash util/run_printer_fi.sh 0 20             # 20 faults per target, ~3.5 h
```

`run_printer_fi.sh` writes `results/fault_injection/fi_printer_C<n>.csv`.
The results (29 Dec 2026, 20 per target on C0 to C4) are in
`results/README.md`.

Two more targets and multi-bit upsets were added on 31 Dec 2026. Target
`core` flips other flip-flops of the core (ten registers of the decode and
fetch stages). Target `periph` flips the state of the motion, PWM, heater
watchdog, thermal interlock and system watchdog blocks: copy 0 of the voted
state in C2 and C3, and of the safety blocks (indices 7 to 10) in C4; the
plain register otherwise. `--width n` flips n
adjacent bits. With `JOB=fi4` a run is the whole four-layer job. In the
kernel workload (`fi_workload`) peripheral faults are all masked, because the
kernel does not use the peripherals and does not report event 15. Use the
printer workloads for `periph`.

Run times from the smoke runs (31 Dec 2026, C2, `--jobs` default, with
Vivado building on the same machine, so expect less on a free one):

| Workload | Cycles per run | Wall time |
|---|---|---|
| Kernel (`fi_workload`) | 0.72 M | 8 runs per target in about a minute |
| One-layer job (`printer_fi`) | 29.6 M | golden and 12 runs in about 67 minutes |
| Four-layer job (`printer_fi4`) | 76.2 M | golden and 4 runs in about 92 minutes |

A full four-layer campaign of 100 runs on each of `periph`, `ram` and `core`
is 300 runs per configuration, so it is a matter of days for all five. Run
it one configuration at a time, overnight, with `JOB=fi4`. Rebuild the C4
simulator (`bash util/build_printer_sim.sh 4 fi`) before its runs, since C4's
peripherals are no longer voted.

## Inspection model

- `python3 util/inspect_ref.py check --seeds 4` compiles `sw/c/inspect/`
  on the host and checks it bit for bit against the Python reference: every
  layer, the logits and the verdict, over random models, frames, patch masks
  and hook flags. It ends with `ALL PASS`. CI runs it, and also regenerates
  the model headers (`inspect_ref.py gen --seed 1`) and fails if they differ
  from the committed ones.
- `util/run_inspect_bench.sh [simulator]` runs `inspect_bench` in Verilator:
  the global network, one patch, and one patch with the hooks, each checked
  against the golden logits, with cycles and cycles per MAC. It ends with
  `INSPECT: PASS`. It takes about 9 minutes.
- `python3 util/inspect_fi.py --runs 1000` flips bits in weights,
  activations and accumulators of the Python reference over a full window,
  with the hooks off and on, and writes
  `results/fault_injection/fi_inspect_sw.csv`.

## Compliance

The core itself is checked with `riscv-arch-test` under RISCOF (92/92 against
Sail). See the README. It is not in CI because it needs Sail and takes several
minutes.

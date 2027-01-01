# Building the Hardened RISC-V SoC

**Target:** RealDigital Boolean Board — AMD Spartan-7 XC7S50-CSGA324
**Core:** lowRISC Ibex (SystemVerilog)
**Scope:** WP0 preparation through WP2 hardening

---

## The one rule

**Never have two unproven things at once.** Every stage below must run before the
next begins. When something breaks — and it will — you want exactly one candidate
cause. Most FPGA projects fail because three new things were introduced together
and the bug could be in any of them.

---

## Stage 0 — Toolchain (2–3 days)

Nothing here is your code. The point is to prove the tools work before you have
anything of your own to blame.

| Tool | Purpose | Notes |
|---|---|---|
| Vivado ML Standard | Synthesis, P&R, bitstream | Free edition covers XC7S50. Large download; start it early. |
| RISC-V GCC (`riscv32-unknown-elf`) | Compiler | Use a prebuilt toolchain. Do not build from source. |
| Verilator | Fast RTL simulation | Where you will spend most debugging time. |
| FuseSoC | Build orchestration | Ibex uses it. `pip install fusesoc`. |
| Python 3, srecord, git | Utilities | |

**Exit criterion:** build and run Ibex's `simple_system` in Verilator, and see
hello-world print.

```bash
git clone https://github.com/lowRISC/ibex-demo-system.git
cd ibex-demo-system
pip3 install -r python-requirements.txt
fusesoc --cores-root=. run --target=sim --setup --build lowrisc:ibex:demo_system
```

If this fails, fix it now. Everything downstream assumes it works.

---

## Stage 1 — Port `ibex_demo_system` to the Boolean Board (2–3 weeks)

**Start from `ibex_demo_system`, not `simple_system`.** The demo system already
has a working FPGA flow, GPIO, UART, timer, SPI, PWM and a debug module. It
targets an Arty A7 — also a 7-series part — so the port is a retarget rather
than a rewrite.

### What actually changes

1. **Constraints file.** Get the master XDC from RealDigital's Boolean Board
   page and cut it down to the pins you use. Start with: 100 MHz clock, one
   LED, one button, UART TX/RX.
2. **Clock.** Boolean Board has a 100 MHz oscillator. Add a Clocking Wizard IP
   to generate your system clock. **Start at 25–50 MHz.** You can raise it once
   timing closes; starting fast wastes days on timing failures that tell you
   nothing.
3. **Memory.** Swap behavioural RAM for Xilinx block RAM. Either infer it with
   the right coding style or instantiate the Block Memory Generator. Budget:
   **300 KB usable on this device** — see Stage 3.
4. **Board target.** Add a `boolean` target to the `.core` file, copying the
   Arty target and changing part number to `xc7s50csga324-1`.

### Order of bring-up

```
blink an LED from your own Verilog     → proves toolchain + constraints + clock
    ↓
Ibex boots, UART prints                → proves core + memory + bus
    ↓
riscv-arch-test passes under RISCOF    → proves the core is actually correct
    ↓
CI pipeline runs on every push         → proves you will notice when it breaks
```

**Do the LED first.** It is trivially simple and it isolates every environment
problem — wrong pin, wrong voltage standard, wrong part number — before Ibex is
in the picture.

### Exit criterion (this is the M2 gate)

- Ibex boots on hardware and prints over UART
- `riscv-arch-test` passes via RISCOF
- CI green on every push
- Bus adapter specified (Stage 2)

---

## Stage 2 — Freeze the bus adapter (3 days, before any peripheral)

This is the single highest-leverage step in the whole build, and it takes almost
no time. Do it **before** you write a single peripheral.

Ibex's memory interface is already simple, so adopt it verbatim as your internal
peripheral bus:

```systemverilog
// The only interface any of your modules ever sees.
typedef struct packed {
  logic        req;      // request valid
  logic [31:0] addr;
  logic        we;       // 1 = write
  logic [3:0]  be;       // byte enables
  logic [31:0] wdata;
} bus_req_t;

typedef struct packed {
  logic        gnt;      // request accepted
  logic        rvalid;   // rdata valid (1 cycle after gnt for simple slaves)
  logic [31:0] rdata;
  logic        err;
} bus_rsp_t;
```

**Rules:**
- Every module you write targets `bus_req_t` / `bus_rsp_t`.
- Exactly one module knows what core is underneath: `core_adapter.sv`.
- If you ever switch to NEORV32, you write a Wishbone bridge in that one file
  and nothing else changes.

Write a bus-functional model so peripherals can be tested in Verilator without
the core present. This is worth an afternoon and saves weeks.

### Memory map

Frozen on 30 Oct 2026. The authoritative version, with the bus rules and the
change log, is [bus-and-memory-map.md](bus-and-memory-map.md).

| Base | Size | Region |
|---|---|---|
| `0x0000_0000` | 128 KB | Instruction RAM (BRAM) |
| `0x0002_0000` | 128 KB | Data RAM (BRAM), 48 KB used |
| `0x0004_0000` | 128 KB | Frame buffer (BRAM), 75 KB used |
| `0x1000_0000` | 4 KB | GPIO (LEDs, switches, buttons) |
| `0x1000_1000` | 4 KB | UART |
| `0x1000_2000` | 4 KB | Timer |
| `0x1000_3000` | 4 KB | I²C master |
| `0x1000_4000` | 4 KB | SPI master |
| `0x1000_5000` | 4 KB | PWM (heaters) |
| `0x1000_6000` | 4 KB | Step/dir motion |
| `0x1000_7000` | 4 KB | XADC interface |
| `0x1000_8000` | 4 KB | Camera capture control |
| `0x1000_9000` | 4 KB | QSPI weight streamer |
| `0x1000_F000` | 4 KB | Simulation control (Verilator only) |
| `0x1001_0000` | 4 KB | **Error counters / FDIR** |
| `0x1001_1000` | 4 KB | **Watchdog** |
| `0x1001_2000` | 4 KB | **Scrubber control** |
| `0x1001_3000` | 4 KB | **SEM IP interface** |
| `0x1001_4000` | 4 KB | **Thermal interlock** |
| `0x1001_5000` | 4 KB | **System watchdog** |
| `0x1001_6000` | 4 KB | **Program reload from flash** |
| `0x1001_7000` | 4 KB | **Data RAM scrubber** |
| `0x1A11_0000` | 64 KB | Debug module (JTAG) |

Bold entries are WP2. Reserve the addresses now so the map does not move later.

---

## Stage 3 — Peripherals (6–8 weeks, easiest first)

Each is a small module with its own Verilator testbench. Write the testbench
first — not for purity, but because debugging a peripheral through the core is
miserable.

**Status (31 Oct 2026):** the timer, PWM and SPI master from the demo system
pass their block testbenches (`dv/blocks`) and the whole-system peripheral
test (`sw/c/tests/periph_test`), both in CI. The SPI testbench found that MOSI
changed on the rising SCK edge, which left a mode-0 device no hold time; that
is fixed. SPI also gained an RX register so firmware can read back.

**Status (1 Nov 2026):** the SoC had been building SPI as mode 1, so the
mode-0 fix above was not in the chip; it is now mode 0. The I²C master is
written (`rtl/system/i2c_host.sv`) and passes its block testbench against two
target models, one stretching the clock, and the whole-system test against a
model at 0x50. It is pinned to the second row of PMODA (connector J1). The XADC interface
(`rtl/system/xadc_host.sv`) reads die temperature and the three supplies into
shadow registers; simulation swaps the XADC primitive for a model.

**Status (6 Nov 2026):** `periph_test` passes on the board: timer, SPI
loopback, I²C and XADC (35 °C, VCCINT 1.001 V, VCCAUX 1.793 V, VCCBRAM
1.002 V). The board run found an XADC bug that simulation had missed: DEN was
high during reset, the XADC latched that read and answered it late, and every
later reading landed one register too far on. DEN is now a registered pulse,
and the model flags any DEN during reset. Build: 6,759 LUTs, 32/75 BRAM,
WNS 0.779 ns.

**Status (13 Nov 2026):** the step/dir generator (`rtl/system/motion.sv`) is
written and passes in simulation. It queues segments per axis in the style of
Klipper's step compression: COUNT steps, a first INTERVAL, and an ADD applied
to the interval after each step, so constant speed and linear acceleration
are exact to the clock and the firmware only plans. Queues live in LUT RAM to
keep the flip-flop count down. Endstops stop an axis in hardware. STEP/DIR for
X, Y, Z and E are on PMODB; enables and endstops are not pinned yet. See [testing.md](testing.md) for how to run each level.

**Status (20 Nov 2026):** pins now follow the pin plan in
[chip-printer-spec.md](chip-printer-spec.md), section 8. J1 is the only
connector with XADC aux inputs, so its analogue pairs go to five sensor
inputs (`XadcAuxMask` 0x0307); SPI moves to the GPIO pins between PMODA and
PMODB, I²C to JA4, STEP/DIR and the shared driver enable to PMODD, and the
heaters and LED ring to the servo headers on PWM channels 12–15, out of reach
of the demo programs. Endstops and the HX711 are pinned too; the camera's
pins are reserved. The SPI loopback jumper is now J1 header pins 8 and 9.

The heater watchdog (`rtl/system/watchdog.sv`, `0x1001_1000`) is the first WP2
block. Heater PWM channels are held off unless it is enabled and kicked; once
enabled it cannot be disabled, and a kick with the wrong key trips it. It
passes its block test (checked against four deliberately broken versions) and
the system test, where a heater channel is looped back to a GPIO input.

**Status (21 Nov 2026):** the last two Stage 3 blocks are written and pass in
simulation. The QSPI streamer (`rtl/system/qspi_stream.sv`, `0x1000_9000`)
reads the configuration flash through STARTUPE2 (its clock is the dedicated
CCLK pin) into a 16-word FIFO, pausing the clock when the FIFO is full; a
quad read moves about 5.6 MB/s at the reset clock of 12.5 MHz. Its generic
command engine also reads the ID and status and can set the flash's QUAD bit.
Weights go at flash offset 0x400000, after the bitstream
(`util/program_flash_boolean.tcl`). The camera block
(`rtl/system/cam_capture.sv`, `0x1000_8000`) drives XCLK, samples PCLK, HREF,
VSYNC and D with the system clock, keeps the Y bytes and writes them to the
frame buffer at `0x0004_0000`. Both block tests were run against deliberately
broken versions of their block: the QSPI test caught all seven, the camera
test six of eight; the two it missed cannot show in simulation (a write past
the end of the RAM array, and a sampling point that only matters above the
supported PCLK). The board build with both: 9,856 LUTs, 51 of 75 BRAM tiles
(the frame buffer is 19), timing met with 1.2 ns to spare.

**Status (21 Nov 2026, WP2):** three more protection blocks, in the style of
the heater watchdog (off or safe until firmware arms them, locked once armed,
cleared only with the key):

- a **thermal interlock** (`rtl/system/thermal_guard.sv`, `0x1001_4000`) that
  turns the bed and chamber heaters off when their thermistor reading leaves
  its window or stops arriving, and every heater when the die is outside −40
  to 85 °C, using the samples xadc_host already reads;
- a **system watchdog** (`rtl/system/sys_wdt.sv`, `0x1001_5000`) that resets
  the SoC, except itself and the error counters, when firmware stops kicking
  it, on a bad kick, or at once on an Ibex major alert;
- **error counters** (`rtl/system/err_counters.sv`, `0x1001_0000`) for the
  Ibex alerts, bus errors and the protection events; they survive the
  system watchdog's reset.

Each block test caught every deliberately broken version tried (9, 8 and 5).
The system test runs the system watchdog through two real resets.
The first hardening and fault-injection numbers given here were withdrawn
on 22 Nov (the injector lost some flips); see below and `results/README.md`.

**Status (22 Nov 2026, WP2):** the rest of the protection is in, each with a
block test that caught every deliberately broken version tried:

- **ECC on main RAM** (`rtl/system/ram_ecc.sv`) with a **scrubber**
  (`0x1001_2000`): 7 check bits per word, single flips corrected on reads,
  fetches and in the background, double flips an access fault.
- **Program reload** (`rtl/system/img_loader.sv`, `0x1001_6000`): after a
  system watchdog reset it reloads the program from flash (`0x0038_0000`),
  checks its CRC, then starts the core (`util/make_flash_image.py`).
- **SEM controller** (`0x1001_3000`) for the FPGA's configuration memory, in
  the board bitstream; not yet run on the board.
- The **hardening ladder** C0–C4 below, with C4 as three voted cores.

Every configuration passes `periph_test` and `reload_test` in simulation. In
fault injection, silent corruption falls from 303 of 1,200 faults (C0) to
84 (C1 and C2) and none (C3, C4), and every detected fault is recovered by
the reset and reload. No hardened configuration meets 50 MHz,
because the ECC logic sits in the memory paths. With the 48 KB data RAM
(24 Dec 2026), C1 and C3 run at 40 MHz (board builds +0.64 ns and +0.15 ns of
slack) and C4 at 35 MHz (+0.53 ns; it misses 40 MHz by 0.43 ns), all with
Vivado's timing-driven implementation strategy; C0 meets 50 MHz with
+0.09 ns. C3 costs 59 % more LUTs than C0, C4 109 %. Details and limits:
`results/README.md`.

**Status (23 Nov 2026):** firmware resets the SoC on an unexpected exception
(the system watchdog's new RESET register), and the triplicated core is
brought back into step after an outvote: the system watchdog resets the SoC
100 ms after it at the latest (RESYNC), firmware sooner at a safe point, and
after three such resets in a row, as for a core that has failed for good, it
stops. The SEM command encodings were checked against PG036, and
`sem_campaign` now waits for each injection to finish before the next
command. Board bitstreams for C0 (with `periph_test` and with
`sem_campaign`), C3 and C4 are built; see `doc/testing.md`.

| Order | Module | Drives | Difficulty |
|---|---|---|---|
| 1 | GPIO | LEDs, switches | Trivial — proves the bus |
| 2 | Timer | Control loop tick | Easy |
| 3 | PWM | Heaters, via SSR | Easy |
| 4 | I²C master | MLX90640, BME280, AS5600 | Moderate — clock stretching, multi-byte |
| 5 | SPI master | MAX6675, ADXL345, HX711 | Moderate |
| 6 | XADC wrapper | Thermistors, load cell | Easy — hard macro, DRP interface |
| 7 | Step/dir generator | 4 stepper axes | Moderate — needs a Bresenham or DDA rate generator |
| 8 | Camera capture | OV7670 | **Hardest. Leave until last.** |
| 9 | QSPI streamer | Model weights from flash | Moderate |

### On the BRAM budget

**300 KB usable. This is the binding constraint on the whole design.**

The XC7S50 has 75 block RAM tiles of 36 Kbit. The datasheet's 2.7 Mbit
(337 KB) counts the parity bits, which hold no data in a 32-bit or 8-bit RAM.
Each tile therefore stores 4 KB, and 75 tiles store 300 KB. The first build
confirms it: 128 KB of RAM took 32 tiles.

| Item | Size | Tiles, C0 | Tiles, C1–C4 |
|---|---|---|---|
| Instruction memory | 128 KB | 32 | 32 + 7 check bits |
| Data memory | 48 KB | 12 | 12 + 3 check bits |
| Frame buffer, 320×240 greyscale | 75 KB | 19 | 19 |
| SEM controller | — | 1.5 | 1.5 |
| Free | | 10.5 | 0.5 |
| **Total** | | **75** | **75** |

The hardened builds set the budget, because the same firmware and model have
to run on every rung of the ladder. Their RAM ECC keeps 7 check bits per word
in tiles of its own, which is why the data RAM is 48 KB and not the
64 KB first planned: 64 KB would need 16 + 3.5 tiles and bring C1–C4 to 79 of
75. The data RAM is built as three banks of 4K words
(`rtl/system/ram_2p_banked.sv`), because Vivado builds a RAM whose depth is
not a power of two as if it were the next one up; the frame buffer took 32
tiles as one array and 19 as banks.

The data RAM window in the memory map stays 128 KB; 48 KB of it is
populated, and an access beyond that is an access fault. Consequences:

- **No double buffering** at 320×240. Process each frame as it arrives, or drop
  to 160×120 (19 KB) if you need two buffers.
- **Model weights are constants in the instruction RAM.** The inspection
  networks ([model-architecture.md](model-architecture.md)) need about 13 KB
  of int8 weights, so they are compiled into the program image, where the
  RAM's ECC, scrubber and reload from flash protect them. Streaming from QSPI
  stays available for a larger model. Activations, firmware data and the 8 KB
  stack share the 48 KB data RAM, which leaves roughly 32–36 KB for
  inference.
- **No block RAM left for anything else in C1–C4.** Half a tile is free; any
  later buffer (an accelerator's line buffers, say) has to be LUTRAM.
- **ECC in the parity bits was considered and not used.** The tiles' built-in
  ECC keeps its check bits in the parity bits at no tile cost, but only for
  64-bit words in simple dual-port mode, so every 32-bit store would become a
  read-modify-write and the scrubber, injection hook and counters would have
  to be rebuilt; and a 64 KB data RAM still would not fit (75.5 tiles). The
  soft Hsiao code in `ram_ecc.sv` is used for both RAMs.

Measure utilisation after every peripheral. Discovering you are out of BRAM at
month 8 is a bad way to find out.

### On the camera

The OV7670 has an 8-bit parallel interface: `D[7:0]`, `PCLK`, `HREF`, `VSYNC`,
`XCLK`, plus SCCB (I²C-like) for configuration. Roughly 14 signals — one full
30-pin Pmod connector.

Two things routinely go wrong here:
1. **Timing.** `PCLK` is an input clock from the camera. Treat the capture FSM as
   a separate clock domain and cross into the system domain through a FIFO.
   Do not try to sample it with your system clock.
2. **SCCB.** Similar to I²C but not identical (no ACK on some transactions).
   Many published register sets are wrong. Get a known-good register dump and
   start from it.

Capture greyscale directly by taking the Y bytes from YUV422 and discarding UV.
This halves your bandwidth and skips the debayering problem entirely.

As built (21 Nov), the capture is sampled rather than clocked by PCLK, which
avoids the clock-domain crossing: the camera's CLKRC divider keeps PCLK at a
few MHz, and the block test shows it works up to about 12 MHz with no fixed
relation to the system clock. The register table in `sw/c/common/camera.c`
follows the Linux ov7670 driver's QVGA settings; it still needs checking on a
real camera.

---

## Stage 4 — Software (in parallel from Stage 3)

**Bare-metal C first.** Add FreeRTOS only when the control loops genuinely need
scheduling — probably around the time the outer inspection loop appears.

```
firmware/
  crt0.S              startup, stack, BSS clear
  link.ld             linker script matching the memory map
  drivers/            one .c/.h per peripheral
  control/            PID loops, motion planner, WCET-critical paths
  inspection/         inference, classical CV monitor
  fdir/               fault handling, alert service routines
```

Keep the control loop's worst-case execution time measurable from day one — put
a GPIO pin high on entry and low on exit and watch it on a scope. WCET is an RQ1
metric, so you want it instrumented before you need it.

### Inference: build it in software first

**You almost certainly do not need a hardware accelerator.**

Layer-cadence inspection runs once every 30–60 seconds, not at 30 fps. The
inspection model (`doc/model-architecture.md`) is 13.7 M MACs for a full
320×240 window. Measured in C on the core, it takes 13.7 cycles per MAC:
**4.7 s per window at 40 MHz**, against a budget of 3 s per layer, so the
firmware runs at most 11 of the 20 patches per layer (9 in C4 at 35 MHz) and
covers a full window over two layers. That meets the budget in software
alone.

So: write it in C, measure it, and build a DSP48 accelerator **only if
measurement says you must**. This removes the single hardest custom block from
the critical path. If it does turn out to be too slow, the XC7S50's 120 DSP
slices are there.

---

## Stage 5 — Hardening (WP2, months 4–7)

### Adopted from Ibex — parameters, not code

```systemverilog
ibex_top #(
  .SecureIbex   (1),          // lockstep, hardened PC, RF ECC, bus integrity
  .RegFile      (RegFileFPGA), // FPGA-optimised, not FF or latch
  .RV32M        (RV32MFast),
  .RV32B        (RV32BNone),
  .ICache       (1),
  .ICacheECC    (1),
  .PMPEnable    (1)
) u_core (...);
```

Bring out `alert_minor_o` and `alert_major_internal_o` — these are the signals
your FDIR layer subscribes to.

**As built (21 Nov):** upstream `ibex_top` ties every feature to `SecureIbex`,
and shadow CSRs are off even with it. A small patch
(`vendor/patches/lowrisc_ibex/0002-Separate-hardening-switches.patch`) gives
each its own parameter (`HardenedCore`, `ShadowCSR`, `LockstepEn`,
`RegFileECCEn`, `MemECCEn`), defaulting to the old behaviour, so the ladder
below can be built one step at a time. It also adds `ClockGating`: each
core's clock gate is a BUFGCE, and the clock BUFG can feed only the two next
to it, so C4's three cores run ungated.

### Built by you

| Module | What it does |
|---|---|
| `ecc_enc` / `ecc_dec` | SECDED (Hsiao) on your BRAMs. Formal-verify these — they are small and high-value. |
| `bram_scrubber` | Walks memory during idle cycles, correcting single-bit errors before they accumulate into doubles. |
| `voter3` | Generic 3-input majority voter with mismatch flag. Apply selectively to peripheral control FSMs. |
| `watchdog` | Staged: task → application → core → system reset. |
| `error_counters` | Memory-mapped aggregator: Ibex alerts, ECC corrections, voter mismatches, scrubber hits. **This is the RQ3 dataset.** |
| `safety_envelope` | Hardware interlocks — over-temperature, bounded retry, containment. Must be inhibitable only by hardware. |

**Every one of these is behind a build-time parameter.** The configuration
ladder (C0–C4) is only measurable if each mechanism can be switched off
independently.

### SEM IP

From the Vivado IP catalog: Soft Error Mitigation, which supports Spartan-7.
Wire the command interface to a dedicated UART. Detection, correction,
classification, and — the reason it matters — **error injection**, which is your
configuration-memory fault campaign without beam time.

**Caution:** SEM owns the ICAP primitive. Nothing else in your design can use
ICAP. Decide this early.

---

## Stage 6 — The configuration ladder

Build the same design five times, changing one thing at a time:

| Config | Ibex settings | Your additions |
|---|---|---|
| **C0** | `SecureIbex=0` | none |
| **C1** | `SecureIbex=0` + RF ECC | BRAM ECC, scrubber |
| **C2** | `SecureIbex=0` + RF ECC, hardened PC, shadow CSRs | C1 + voters on peripheral FSMs |
| **C3** | `SecureIbex=1` (adds lockstep) | C2 |
| **C4** | Triplicated core | C1 + voters on the safety blocks only (see below) |

**As built (21 Nov):** one parameter, `HardenConfig` (0–4), in
`ibex_demo_system.sv` and as a FuseSoC option. C2 has the hardened core and
shadow CSRs. Since 30 Dec 2026 it also votes the peripheral state: the
state registers of the PWM, motion, heater watchdog, thermal interlock and
system watchdog blocks are kept in three copies with a majority vote
(`rtl/system/tmr_reg.sv`); the next state is computed from the voted value,
so a flipped copy is rewritten on the next clock, and a disagreement counts
as error counter event 15. C3 keeps it. C4 votes only the safety blocks:
the heater watchdog, the thermal interlock and the system watchdog, which
turn the heaters off on their own (parameter `C4SafetyTmr`, on by default).
With motion and PWM voted as well it needs about 37,000 LUTs, more than the
XC7S50's 32,600; with the safety blocks alone it needs 28,379 and meets
35 MHz (1 Jan 2027). A PWM upset can still turn a heater on, and the voted
interlock and heater watchdog then turn it off. Voting C4's motion and PWM
state is future work. The motion queue's memory is not triplicated. C3 adds lockstep and the bus
integrity bits, which the ECC RAM supplies from its stored check bits. C4 is
three cores, each as in C2, whose outputs are voted bit by bit; a core that
disagrees is outvoted and counted, and the three are back in step after the
next reset. Hardened builds run at 40 MHz (`--SysClkMHz=40`, with
firmware built for `-DSYSCLK_FREQ=40000000`); none meets 50 MHz. Since the
48 KB data RAM (24 Dec 2026) C4 misses 40 MHz and runs at 35 MHz
(`--SysClkMHz=35`, `-DSYSCLK_FREQ=35000000`). Results:
`results/README.md`.

Record for each: LUT / FF / BRAM / DSP utilisation, Fmax, power
(`report_power` + USB meter), control-loop WCET margin, and fault-injection
results.

**C4 may not fit.** That is a result, not a failure — report it.

---

## Month-2 gate checklist

This is the go/no-go. Be strict with yourself; that is the entire point of
having it.

- [x] Vivado, GCC, Verilator, FuseSoC all working
- [x] Own Verilog blinks an LED on the Boolean Board
- [x] `ibex_demo_system` ported; Ibex boots and prints over UART
- [x] `riscv-arch-test` passes under RISCOF
- [x] CI runs on every push
- [x] Bus adapter interface frozen and documented
- [x] Memory map allocated, including WP2 addresses
- [x] Resource utilisation report — know how much fabric is already gone

If the first four are not done by end of month 2, the project re-scopes or
stops. That is what the gate is for.

---

## Where the real risks are

| Risk | Why | What to do |
|---|---|---|
| **BRAM exhaustion** | 300 KB usable; with ECC the hardened builds use 74.5 of 75 tiles | Track utilisation from Stage 3. If the firmware fits in 96 KB, shrinking the instruction RAM frees about 9.5 tiles; dropping to 160×120 frees 14. |
| **Camera capture** | Clock domain crossing plus fiddly SCCB configuration | Leave until last. Start from a known-good register dump. |
| **Timing closure with lockstep** | Doubling core logic makes routing harder | Start at 25 MHz. Raise only when everything works. |
| **SEM/ICAP conflict** | SEM owns the primitive exclusively | Decide early; do not plan any other ICAP use. |
| **Scope creep in peripherals** | Each one feels small; there are nine | Testbench first, then integrate. Never two unproven things at once. |

---

## First week, concretely

1. Start the Vivado download.
2. Clone `ibex-demo-system`, get it running in Verilator.
3. Download the Boolean Board master XDC from RealDigital.
4. Write a 10-line Verilog LED blinker, synthesise it, load it, see it blink.
5. Only then start reading the demo system's FPGA target.

Step 4 is the real milestone. Everything after it is incremental.

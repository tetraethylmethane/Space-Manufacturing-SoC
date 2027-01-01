# Results

Measured results, with the files they come from. Each section says how to
reproduce it. Dates are when the numbers were taken.

**Correction (22 Nov 2026).** The fault-injection results first published
here (commit 9bbb45c) are withdrawn. The injector flipped its bit on the
rising clock edge, the same edge on which the target flop loads its next
value, and Verilator ran the two writes in an order that depended on the
build: in some builds the flop's own update won and the flip vanished. The
injector now flips on the falling edge, between two loads. That section also
said `SecureIbex` includes shadow CSRs; upstream Ibex hard-wires them off.
Both are fixed below.

## Hardening configurations

One parameter, `HardenConfig`, selects what is hardened
(`rtl/system/ibex_demo_system.sv`; FuseSoC option `--HardenConfig`):

| Config | Core | Memory |
|---|---|---|
| C0 | Plain Ibex | Plain |
| C1 | Register-file ECC | ECC on main RAM (39/32 Hsiao), scrubber |
| C2 | C1 + hardened core (PC increment check, multi-bit enables, response checks) and shadow CSRs; peripheral state registers voted (since 30 Dec 2026) | As C1 |
| C3 | C2 + lockstep (a second core two cycles behind) + bus integrity bits | As C1, check bits passed to the core |
| C4 | Three C2 cores, outputs voted bit by bit; of the peripherals only the safety blocks voted (the rest does not fit, see below) | As C1 |

Ibex ties all of these to `SecureIbex`. A vendor patch
(`vendor/patches/lowrisc_ibex/0002-Separate-hardening-switches.patch`) gives
each its own parameter, and adds one to drop the core's clock gate: on the
FPGA each gate is a BUFGCE, and the clock BUFG can feed only the two BUFGs
next to it, so C4's three cores could not be placed with a gate each. C4's
cores run ungated.

All configurations pass `periph_test` and `reload_test` in simulation.

## Cost of hardening (22 Nov 2026)

The full SoC (all peripherals and protection blocks, `periph_test` in RAM),
synthesised with the module hierarchy kept (`-flatten_hierarchy none`) so
the per-block numbers are real. Keeping the hierarchy costs some
optimisation, so these builds are larger and slower than a board build.

| | C0 50 MHz | C1 40 MHz | C2 40 MHz | C3 40 MHz | C4 40 MHz |
|---|---|---|---|---|---|
| LUTs | 12,977 | 15,666 (+21 %) | 15,859 (+22 %) | 19,458 (+50 %) | 26,178 (+102 %) |
| FFs | 10,943 | 12,569 | 12,685 | 15,457 | 18,318 |
| BRAM tiles (of 75) | 52 | 59 | 59 | 59 | 59 |
| DSPs | 11 | 11 | 11 | 21 | 31 |
| WNS | +0.348 ns | +0.336 ns | +0.963 ns | −0.198 ns | −1.598 ns |
| Fmax estimate | 50.9 MHz | 40.5 MHz | 41.6 MHz | 39.7 MHz | 37.6 MHz |
| On-chip power (estimate) | 0.316 W | 0.315 W | 0.315 W | 0.329 W | 0.343 W* |

\* C4 skips Vivado's BRAM power optimisation, which crashes Vivado 2025.1 on
this design (`util/hardening_build.tcl`), so its power is not comparable.

At 50 MHz no hardened configuration meets timing (C1 −3.6 ns, C2 −3.2, C3
−3.9, C4 −5.7; full table in `hardening/summary.md`). The worst paths:

- C1: decoded instruction to the event counters, 21 logic levels.
- C2: register-file ECC check, store data, RAM ECC encode, 24 levels.
- C3: RAM read, ECC correction, load data, register-file ECC encode, 22 levels.

The ECC logic sits in the memory paths themselves, so reaching 50 MHz needs a
pipeline stage on the bus, which the frozen bus contract rules out. Hardened
builds therefore run at 40 MHz (`--SysClkMHz=40`, firmware built with
`-DSYSCLK_FREQ=40000000`).

Board builds (`util/board_build.tcl`, hierarchy optimised; 23 Nov, with the
resync and software reset in the system watchdog):

| | C0 50 MHz | C3 40 MHz | C4 40 MHz |
|---|---|---|---|
| LUTs | 12,174 | 18,964 | 25,989 (80 % of the device) |
| BRAM tiles | 52.5 | 59.5 | 59.5 |
| WNS | +0.215 ns | +0.077 ns | 0.000 ns |

All include the SEM controller, and all use Vivado's timing-driven
implementation strategy (`perf`); C4 also skips the BRAM power optimisation
(`nobrampwr`). With the default strategy C0 missed by 0.04 ns and C4 by about
1 ns. C4 meets timing with no slack at all: its worst paths run from one
core's instruction register through the vote (30 logic levels) on a nearly
full device, so anything added to it will need another look. None has been
run on the board yet.

### With the 48 KB data RAM (24 Dec 2026)

The data RAM (`u_dram`, 12 tiles, plus 3 for its check bits in C1–C4)
fills the block RAM and lengthens the load path, so the ladder was built
again. Board builds, same settings as above (`perf`; C4 also `nobrampwr`):

| | C0 50 MHz | C1 40 MHz | C2 40 MHz | C3 40 MHz | C4 40 MHz | C4 35 MHz |
|---|---|---|---|---|---|---|
| LUTs | 12,820 | 16,504 (+29 %) | 16,749 (+31 %) | 20,368 (+59 %) | 26,500 | 26,839 (+109 %) |
| FFs | 11,374 | 13,342 | 13,465 | 16,230 | 19,022 | 19,160 |
| BRAM tiles | 64.5 | 74.5 | 74.5 | 74.5 | 74.5 | 74.5 |
| WNS | +0.091 ns | +0.638 ns | +0.763 ns | +0.153 ns | −0.429 ns | +0.530 ns |

C0 to C3 and C4 at 35 MHz were rebuilt on 29 Dec 2026, with the signed
CoreXY compare in the motion block; the C4 40 MHz build is from 24 Dec.
Before the rebuild C0 to C3 had +0.059, +1.107, +0.407 and +0.558 ns, and
C4 at 35 MHz +0.455 ns: placement alone moves the slack by
this much, so the differences are not attributed to the change.

### With the voted peripheral state (31 Dec 2026)

C2 and C3 vote the state registers of the motion, PWM, heater watchdog,
thermal interlock and system watchdog blocks (`tmr_reg`, error counter
event 15). Board builds again, same settings:

| | C2 40 MHz | C3 40 MHz | C4 35 MHz |
|---|---|---|---|
| LUTs | 22,899 (+79 %) | 26,211 (+104 %) | 26,985 (+110 %) |
| LUTs before (29 Dec) | 16,749 | 20,368 | 26,839 |
| FFs | 18,608 | 21,379 | 19,157 |
| BRAM tiles | 74.5 | 74.5 | 74.5 |
| WNS | +0.354 ns | +0.060 ns | +0.477 ns |

Percentages are against C0 (12,820). Where the voting goes, from the
hierarchical utilisation of the routed C2 build against C1 (no voting):

| Block | C1 LUTs | C2 LUTs | Added |
|---|---|---|---|
| Motion (4 axes and the CoreXY limits) | 1,468 | 3,200 | +1,732 |
| PWM (16 channels, about 140 each) | 390 | 2,667 | +2,277 |
| Thermal interlock | 328 | 1,095 | +767 |
| System watchdog | 74 | 700 | +626 |
| Heater watchdog | 87 | 354 | +267 |
| Total | | | about +5,670 |

Most of it is the voter and the mismatch detector on every state bit, which
the `keep` attributes stop the tools from sharing. C4 with every
peripheral voted needed 36,957 LUTs, more than the XC7S50's 32,600, and
placement failed. The C4 35 MHz column above is C4 with plain peripherals.

### C4 with the safety blocks voted (1 Jan 2027)

C4 now votes only the safety blocks: the heater watchdog, the thermal
interlock and the system watchdog (`C4SafetyTmr`, on by default). Motion and
PWM stay plain. Board build, same settings (`nobrampwr perf`):

| | C4 plain peripherals | C4 safety blocks voted |
|---|---|---|
| LUTs | 26,985 (83 %) | 28,379 (87 %, +121 % on C0) |
| FFs | 19,157 | 20,301 |
| BRAM tiles | 74.5 | 74.5 |
| WNS at 35 MHz | +0.477 ns | +0.512 ns |

| Block, C4 | Plain LUTs | Voted LUTs | Added |
|---|---|---|---|
| Thermal interlock | 290 | 998 | +708 |
| System watchdog | 330 | 737 | +407 |
| Heater watchdog | 146 | 316 | +170 |

The whole design grows by 1,394 LUTs. A PWM upset can still turn a heater
on; the voted interlock and heater watchdog then turn it off. Voting C4's
motion and PWM state, or a larger device, is future work.

C4's debug module reports about 3,000 LUTs against 1,043 in C1, with the
same registers (896 flip-flops in both). The extra LUTs, mostly under
`i_dm_sba` (983 LUTs, 3 flip-flops) and `i_dm_csrs`, take their inputs from
the registers of every peripheral and of all three cores: they are the bus's
read-data multiplexer, which Vivado merged into the debug module's hierarchy
when it flattened the design. The debug module itself does not grow, and
leaving it out would save about its C1 size, not 3,000 LUTs.

The like-for-like cost of the core mechanisms is therefore the 29 Dec table
above (C2 +31 %, C3 +59 %, C4 +109 %); the peripheral voting adds a further
6,150 LUTs in C2 and 5,843 in C3 (48 % and 46 % of C0); the block total
above is smaller because the rest is spread through the design.

C4 no longer meets 40 MHz. Its worst path runs from one core's instruction
register to the write port of the instruction RAM's check bits, and three
quarters of its delay is routing on a device with 81 % of its LUTs used. C4
therefore runs at 35 MHz (`--SysClkMHz=35`, firmware built with
`-DSYSCLK_FREQ=35000000`); `clkgen_boolean` takes the PLL's VCO to
1,400 MHz for that clock. C2 meets 40 MHz. With the hierarchy kept, the
builds miss by more (C1 −0.099 ns, C3 −0.839 ns, C4 at 40 MHz −2.645 ns;
C0 +0.089 ns), so only the board builds decide the clock.

Where the cost goes (LUTs / FFs, 40 MHz builds):

| Block | C0 | C1 | C3 | C4 |
|---|---|---|---|---|
| Ibex (`u_top`) | 2,845 / 1,369 | 5,010 / 2,583 | 8,744 / 5,402 | 5,058 / 2,743 per core, three cores |
| Register file | 109 / 0 | 2,145 / 1,209 | 2,044 / 1,209 | 2,002 / 1,209 per core |
| Lockstep core | — | — | 3,487 / 2,625 | — |
| Main RAM | 120 / 189 | 699 / 499 | 713 / 499 | 701 / 499 |

- **Register-file ECC is most of C1.** At 39 bits wide the register file no
  longer fits LUTRAM and is built from flip-flops.
- **RAM ECC** costs 7 BRAM tiles (the check bits) and about 600 LUTs (encode,
  decode, read-modify-write for byte stores, scrubber).
- **Lockstep** adds about 3,500 LUTs and 10 DSPs; **voting** adds two whole
  cores, about 10,000 LUTs and 20 DSPs.
- Peripherals and protection blocks are the same in every configuration to
  within a few LUTs.

Files: `hardening/summary.md` (every build, every block);
`hardening/c<config>_<MHz>-{util,util_hier,timing,power}.rpt`. Reproduce
with `util/hardening_builds.ps1` (about an hour per build).

## Fault injection (25 Dec 2026, with the 48 KB data RAM)

Single-bit flips in the Verilator model (target `sim_fi`, injector
`dv/verilator/fault_inject.sv`) while the core runs a fixed workload
(`sw/c/tests/fi_workload`: matrix multiply, sort and CRC-32, 684k cycles in
C0 and 717k in C1–C4). The workload's data are in the data RAM.
300 faults per target at random cycles and bits, the same faults (seed 1) in
every configuration, so the columns are a paired comparison. The program's
image is in the simulated flash, so the loader reloads it after a fault
reset. In C4 the faults hit the first of the three cores.

The workload behaves as flight firmware would: an exception resets the SoC,
and in C4 a core that was outvoted is brought back into step by a reset at a
safe point (before the result is printed). The system watchdog would force
that reset 100 ms after the outvote anyway.

Each run is compared with a fault-free run and sorted into: *masked* (right
result, nothing raised); *corrected* (right result; ECC corrected it, or the
vote outvoted it and the resync reset followed); *detected* (an Ibex alert, a
system watchdog reset or an exception, each followed by a reset); *silent*,
the worst case (wrong result or no result, nothing raised).

Silent / detected / corrected, out of 300 per target:

| Target | C0 | C1 | C2 | C3 | C4 |
|---|---|---|---|---|---|
| Register file | **77** / 25 / 0 | 0 / 101 / 0 | 0 / 101 / 0 | 0 / 101 / 0 | 0 / 0 / 191 |
| Instruction register (ID stage) | **69** / 117 / 0 | **68** / 104 / 0 | **68** / 104 / 0 | 0 / 263 / 0 | 0 / 0 / 239 |
| PC (ID stage) | **7** / 58 / 0 | **6** / 46 / 0 | 0 / 259 / 0 | 0 / 300 / 0 | 0 / 0 / 259 |
| Data RAM (workload data) | **134** / 0 / 0 | 0 / 0 / 141 | 0 / 0 / 141 | 0 / 0 / 141 | 0 / 0 / 141 |
| **Total silent** | **287** | **74** | **68** | **0** | **0** |

Before the data RAM (23 Nov 2026, workload data in the main RAM) the totals
were 303, 84, 84, 0 and 0. The data RAM's ECC is counted in its own error
counters, which the workload reports since 25 Dec 2026; the data RAM rows
were rerun with the same faults once it did (the kernel is unchanged, the
report at the end prints two more counters).

Findings:

- **Silent corruption falls from 287 of 1,200 to none** in C3 and C4 (fewer
  than about 0.25 % at 95 % confidence).
- **Data RAM ECC corrects every memory flip that mattered**, 141 of 141,
  from C1 on. In C0 those flips gave 134 wrong answers with no warning.
- **Each layer covers specific state.** Register-file ECC catches every
  register fault from C1; the PC check catches every PC fault from C2 (C1
  still lets 6 through); the instruction register is covered only by
  lockstep (C3) or voting (C4).
- **Every detected fault is recovered**: after the reset and reload the
  workload gives the right answer. That includes all 135 exceptions in C0,
  which recover now that an exception resets the SoC. Runs are limited in
  simulated cycles, four times the fault-free run, so machine load cannot
  change an outcome.
- **Detection is broad, and each detection costs a reset.** The PC check and
  lockstep flag any divergence, including ones the program would have
  survived: in C3 all 300 PC flips cause a reset and a reload, where C0
  survived 235 of them unaided.
- **Voting recovers without losing the result**: in C4 every fault in the
  first core was outvoted, the resync reset brought the cores back into step,
  and all 1,200 runs gave the right answer.
- **The reload matters.** A second C3 campaign without the program image in
  flash (`fi_C3_noreload.csv`) left 1 instruction-register fault failing
  after the reset (2 before the data RAM): lockstep compares the two cores
  two cycles apart, so a store from the faulty core reached RAM before the
  alert, and corrupted the program itself. With the reload all 263
  recovered. A flight board must
  therefore have the image in flash; firmware can check RELOAD STATUS after
  a reset (`2`, no image, means it is running on whatever RAM held).

Limits:

- One workload, and four targets: the architectural and ID-stage state, not
  every flip-flop.
- The simulator uses Ibex's flip-flop register file, where the FPGA uses
  LUTRAM (C0) or flip-flops (C1 up).
- In C4 a second fault in another core before the resync reset (100 ms at
  most) is not outvoted. A core that fails for good brings the mismatch back
  after every reset; after three resync resets in a row the system watchdog
  stops forcing them, and the other two cores carry on outvoting it.
- Upsets in the FPGA's configuration memory are not modelled here. The SEM
  controller is in every board bitstream (`0x1001_3000`), and its command
  encodings match AMD PG036 (v4.1, Figures 3-14 to 3-16). The board-side
  campaign, `sw/c/tests/sem_campaign` (bitstream `build_dram_board_sem`),
  has not been run on the board yet; in simulation, against a behavioural
  model of the controller, it corrects every injection. See
  `doc/testing.md`.

Files: `fault_injection/fi_C<n>.csv` and `fi_C3_noreload.csv`, one row per
fault. Reproduce: build each simulator (`fusesoc ... --target=sim_fi
--HardenConfig=<n>`, see `doc/testing.md`) and run `util/fault_campaign.py`
(one to two hours per configuration on two cores).

### Inspection model (25 Dec 2026)

A first, small RTL campaign on the model's workload (`fi_inspect`: one patch
and the global network, random weights), C0, 20 faults per target, the same
faults with the hooks off and on:

| Target | Hooks off: masked / benign / silent / detected | Hooks on: masked / benign / silent / detected |
|---|---|---|
| Weights in the instruction RAM | 12 / 8 / 0 / 0 | 10 / 0 / 0 / 10 |
| Activations and results in the data RAM | 15 / 5 / 0 / 0 | 16 / 3 / 0 / 1 |
| Register file | 12 / 5 / 1 / 2 | 12 / 1 / 0 / 7 |

*Benign*: the logits changed, the verdict did not; *detected* includes the
hooks' own detections and, for the register file, traps and watchdog
resets. Every weight fault that changed the output is caught by the weight
CRC with the hooks on. The sample is too small for rates; the full-window
software campaign is in `fault_injection/fi_inspect_sw.csv` and
`doc/model-architecture.md` section 8. Files:
`fault_injection/fi_inspect_C0.csv`, `fi_inspect_hooks_C0.csv`.

### Printer firmware (29 Dec 2026)

The same injector, with the core running the real printer firmware
(`printer_fi`, `sw/c/printer`) through a one-layer job against the printer
model (`jobs/fi_job.gcode`: home, heat, a 6 mm square, inspect, cool; 29.5 M
cycles). The run's result is a CRC over the head position, the FDIR state
and the layer verdicts, so a fault that misplaces the head or changes a
verdict counts as wrong. 20 faults per target at random cycles and bits, the
same faults (seed 1) in every configuration. The RAM target is any word of
the firmware's data (`--ram-symbols '.*'`). *Detected* here also counts the
firmware's own checks (FDIR and the layer check) catching the fault.

Silent / detected / corrected, out of 20 per target:

| Target | C0 | C1 | C2 | C3 | C4 |
|---|---|---|---|---|---|
| Register file | **1** / 4 / 0 | 0 / 8 / 0 | 0 / 8 / 0 | 0 / 8 / 0 | 0 / 0 / 14 |
| Instruction register (ID stage) | 0 / 7 / 0 | 0 / 6 / 0 | 0 / 6 / 0 | 0 / 19 / 0 | 0 / 0 / 18 |
| PC (ID stage) | 0 / 4 / 0 | 0 / 2 / 0 | 0 / 18 / 0 | 0 / 20 / 0 | 0 / 0 / 19 |
| Data RAM | 0 / 0 / 0 | 0 / 0 / 20 | 0 / 0 / 20 | 0 / 0 / 20 | 0 / 0 / 20 |
| **Total silent** | **1** | **0** | **0** | **0** | **0** |

The rest of each row is masked. Every fault that ended in a reset (an
alert, a trap or the watchdog) was recovered: the chip rebooted, the loader
put the program back and the job finished with the right result. The 8
faults the firmware caught itself (6 in C0, 1 each in C1 and C2) ended
differently: FDIR raised a fault and halted or paused the job (its usual,
safe response), so the print was left unfinished.

Findings:

- **The firmware masks far more than the synthetic workload.** Most of a
  print is spent waiting on heaters and motion, so in C0 64 of 80 faults
  changed nothing (the synthetic workload: 1,200 faults gave 287 silent).
- **The one silent failure is a hang.** A register-file flip in C0 (cycle
  12.8 M, register 22, bit 13) left the firmware running and kicking the watchdog
  but never finishing the job, with nothing raised. From C1 the register-file
  ECC flags the same faults.
- **The firmware's own checks catch some faults on C0**, 6 of 80, and stop
  the job safely. From C1 the hardware catches most of these first and
  recovers them with a reset, so the job finishes.
- **The ladder behaves as on the synthetic workload**: the PC check covers
  the PC from C2, lockstep adds the instruction register in C3, and voting
  in C4 corrects 71 of 80 with no reset. Data RAM ECC corrects every flip
  from C1, although in C0 the same 20 flips changed nothing.

Limits: 20 faults per target is a small sample. No silent failure in 80
faults bounds the rate for one configuration below about 3.7 % (95 %
confidence); none in the 320 faults on C1–C4 bounds it below about 0.9 %.
One job, one layer, and the same four targets as above.

Files: `fault_injection/fi_printer_C<n>.csv`. Reproduce with
`util/run_printer_fi.sh <n>` (see `doc/testing.md`; about 3.5 hours per
configuration on four cores, C4 about 6).

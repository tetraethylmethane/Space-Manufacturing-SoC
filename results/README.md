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
| C2 | C1 + hardened core (PC increment check, multi-bit enables, response checks) and shadow CSRs | As C1 |
| C3 | C2 + lockstep (a second core two cycles behind) + bus integrity bits | As C1, check bits passed to the core |
| C4 | Three C2 cores, outputs voted bit by bit | As C1 |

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

Board builds (default flow, hierarchy optimised):

| | C0 50 MHz | C3 40 MHz | C4 40 MHz |
|---|---|---|---|
| LUTs | 12,262 | 19,021 | 26,518 (81 % of the device) |
| BRAM tiles | 52.5 | 59.5 | 59.5 |
| WNS | +0.207 ns | +0.721 ns | +0.046 ns |

All include the SEM controller. None has been run on the board yet. C4 meets
40 MHz only with Vivado's performance strategies
(`util/board_build.tcl ... nobrampwr perf`); with the defaults it missed by
1.07 ns. Its worst path runs from one core's instruction register through
the vote into the RAM's check-bit encoder (30 logic levels), on a nearly
full device, so it has almost no margin for anything added later.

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

## Fault injection (22 Nov 2026)

Single-bit flips in the Verilator model (target `sim_fi`, injector
`dv/verilator/fault_inject.sv`) while the core runs a fixed workload
(`sw/c/tests/fi_workload`: matrix multiply, sort and CRC-32, 715k cycles).
300 faults per target at random cycles and bits, the same faults (seed 1) in
every configuration, so the columns are a paired comparison. The program's
image is in the simulated flash, so the loader reloads it after a fault
reset. In C4 the faults hit the first of the three cores.

Each run is compared with a fault-free run and sorted into: *masked* (right
result, nothing raised); *corrected* (right result; ECC corrected it or the
vote outvoted it, and it was counted); *detected* (an Ibex alert, a system
watchdog reset or an exception); *silent*, the worst case (wrong result or
no result, nothing raised).

Silent / detected / corrected, out of 300 per target:

| Target | C0 | C1 | C2 | C3 | C4 |
|---|---|---|---|---|---|
| Register file | **71** / 24 / 0 | 0 / 100 / 0 | 0 / 100 / 0 | 0 / 100 / 0 | 0 / 0 / 194 |
| Instruction register (ID stage) | **75** / 90 / 0 | **76** / 101 / 0 | **78** / 101 / 0 | 0 / 274 / 0 | 0 / 0 / 253 |
| PC (ID stage) | **9** / 41 / 0 | **4** / 49 / 0 | 0 / 257 / 0 | 0 / 300 / 0 | 0 / 0 / 258 |
| RAM (workload data) | **132** / 0 / 0 | 0 / 0 / 137 | 0 / 0 / 137 | 0 / 0 / 137 | 0 / 0 / 137 |
| **Total silent** | **287** | **80** | **78** | **0** | **0** |

Findings:

- **Silent corruption falls from 287 of 1,200 to none** in C3 and C4 (fewer
  than about 0.25 % at 95 % confidence).
- **RAM ECC corrects every memory flip that mattered**, 137 of 137, from C1
  on. In C0 those flips gave 132 wrong answers with no warning.
- **Each layer covers specific state.** Register-file ECC catches every
  register fault from C1; the PC check catches every PC fault from C2; the
  instruction register is covered only by lockstep (C3) or voting (C4).
- **Detection is broad, and each detection costs a reset.** The PC check and
  lockstep flag any divergence, including ones the program would have
  survived: in C3 all 300 PC flips cause a reset and a reload, where C0
  survived 250 of them unaided.
- **Voting recovers without a reset**: in C4 every fault in the first core
  was outvoted, and all 1,200 runs gave the right answer.
- **Recovery.** Every detected run in C3 ended with the right answer after
  the reset. A second C3 campaign without the flash image
  (`fi_C3_noreload.csv`) gave the same result, because lockstep stops the
  core before a corrupted store reaches RAM; the reload matters when the
  program image itself is damaged, which `reload_test` checks.
- **Exceptions are not recovered** in C0 to C2: the workload's trap handler
  reports and stops. A flight build should reset on an unexpected exception.
- **Undetected hangs.** In C0, one instruction-register flip corrupted the
  workload's own reporting code: it printed one wrong result, then kept
  printing results without the counter line and never halted.

Limits:

- One workload, and four targets: the architectural and ID-stage state, not
  every flip-flop.
- The simulator uses Ibex's flip-flop register file, where the FPGA uses
  LUTRAM (C0) or flip-flops (C1 up).
- **After C4 outvotes a core, that core stays out of step until the next
  reset**, so a second fault in another core before then is not outvoted.
  Firmware should reset at a safe point when error counter 9 (core
  outvoted) rises; that is not done yet.
- Upsets in the FPGA's configuration memory are not modelled. The SEM
  controller is built into the board bitstreams (`0x1001_3000`) but has not
  run on the board; `sw/c/tests/sem_campaign` is the board-side campaign,
  and its injection address encoding must be checked against AMD PG036
  before use.

Files: `fault_injection/fi_C<n>.csv` and `fi_C3_noreload.csv`, one row per
fault. Reproduce: build each simulator (`fusesoc ... --target=sim_fi
--HardenConfig=<n>`, see `doc/testing.md`) and run `util/fault_campaign.py`
(about an hour per configuration on two cores).

# Results

Measured results, with the files they come from. Each section says how to
reproduce it. Dates are when the numbers were taken.

## Hardened core against the baseline (21 Nov 2026)

Two builds of the full SoC (all peripherals and protection blocks, the
peripheral test in RAM), identical except for Ibex's `SecureIbex` parameter.
`SecureIbex=1` adds a second, delayed copy of the core run in lockstep, ECC
on the register file, integrity bits on the bus, a hardened PC and shadow
CSRs. Both were synthesised with the module hierarchy kept
(`-flatten_hierarchy none`) so the per-block numbers are real; Vivado's
default optimises across module boundaries and then reassigns the logic, so
per-block numbers from the normal board build are not reliable. Keeping the
hierarchy costs some optimisation: the baseline here is 11,462 LUTs against
9,856 for the normal board build (which also lacks the protection blocks).

| | Baseline (SecureIbex=0) | SecureIbex=1 | Change |
|---|---|---|---|
| LUTs | 11,462 | 17,579 | +53 % |
| FFs | 9,616 | 13,686 | +42 % |
| BRAM tiles | 51 | 51 | 0 |
| DSPs | 11 | 21 | +10 (the second core's multiplier) |
| WNS at 50 MHz | +0.627 ns | **−2.277 ns** | fails timing |
| Fmax estimate | 51.6 MHz | 44.9 MHz | −13 % |
| On-chip power (Vivado estimate) | 0.304 W | 0.329 W | +8 % |

Per block (LUTs / FFs):

| Block | Baseline | SecureIbex=1 |
|---|---|---|
| Ibex (`u_top`, all of it) | 2,855 / 1,369 | 8,818 / 5,338 |
| Main core | 2,745 / 1,368 | 3,294 / 1,527 |
| Lockstep core | — | 3,476 / 2,598 |
| Register file | 109 / 0 | 2,084 / 1,209 |
| Thermal interlock | 420 / 311 | 424 / 311 |
| System watchdog | 164 / 122 | 171 / 122 |
| Error counters | 197 / 169 | 299 / 270 |
| Heater watchdog | 173 / 116 | 164 / 116 |

Findings:

- **SecureIbex does not meet 50 MHz.** The worst path runs from a frame-buffer
  BRAM through the bus and the core into the register file (22.2 ns, 18
  levels, 75 % routing). The build guide's advice holds: run the hardened
  core at a lower clock (the path needs about 22.3 ns, so 40 MHz would pass)
  or pipeline the bus. This was not rebuilt at 40 MHz.
- **The register file moves out of LUTRAM.** With ECC it is 39 bits wide and
  Vivado builds it from flip-flops (1,209 FFs, 2,084 LUTs), which is most of
  the cost outside the second core.
- **The error counters grow** only because the alert inputs are constant 0 in
  the baseline, so Vivado removed those counters there.
- Everything outside Ibex is the same to within a few LUTs.

Files: `hardening/summary.md`; `hardening/secure0-*.rpt` and
`hardening/secure1-*.rpt` (utilisation, hierarchical utilisation, timing,
power). Reproduce with `util/hardening_builds.ps1` (about 40 minutes per
build).

## Fault injection (21 Nov 2026)

Single-bit flips in the Verilator model (target `sim_fi`, injector
`dv/verilator/fault_inject.sv`) while the core runs a fixed workload
(`sw/c/tests/fi_workload`: matrix multiply, sort and CRC-32, 686k cycles).
Each run is compared with a fault-free run. 300 faults per target, at
uniformly random clock cycles and bits; the same 1,200 faults (seed 1) were
used for both configurations, so the two columns are a paired comparison.

Outcomes: *masked* (right result, nothing raised); *SDC*, silent data
corruption (wrong result, nothing raised); *alert* (an Ibex alert, after
which the system watchdog resets the SoC); *watchdog* (a hang or bad kick
caught by the system watchdog); *trap* (the core took an exception);
*garbled* (finished, but the report line itself was corrupted).

| Target | Config | Masked | SDC | Alert | Watchdog | Trap | Garbled |
|---|---|---|---|---|---|---|---|
| Register file | Baseline | 205 | **72** | 0 | 10 | 12 | 1 |
| | SecureIbex | 200 | **0** | 100 | 0 | 0 | 0 |
| Instruction register (ID stage) | Baseline | 165 | **47** | 0 | 18 | 70 | 0 |
| | SecureIbex | 106 | **0** | 194 | 0 | 0 | 0 |
| PC (ID stage) | Baseline | 252 | **5** | 0 | 24 | 19 | 0 |
| | SecureIbex | 21 | **0** | 279 | 0 | 0 | 0 |
| RAM (workload data) | Baseline | 171 | **129** | 0 | 0 | 0 | 0 |
| | SecureIbex | 171 | **129** | 0 | 0 | 0 | 0 |

Findings:

- **SecureIbex removed every silent corruption in the core**: 124 of 900
  core faults (13.8 %) in the baseline, 0 of 900 with SecureIbex (fewer than
  about 0.3 % at 95 % confidence). Detection rose from 153 to 573 runs.
- **Lockstep flags more than strictly matters.** Masked PC faults fall from
  252 to 21, because lockstep reports any divergence, including ones the
  program would have recovered from. Each costs a reset.
- **RAM is unprotected in both.** 43 % of data-RAM flips corrupt the result,
  silently, in both configurations. This is the case for BRAM ECC and the
  scrubber (still to build).
- **Detection is not always recovery.** In one instruction-register case per
  configuration, a corrupted store reached RAM before the fault was caught.
  The reset does not reload RAM, so the restarted program kept failing; the
  system watchdog then reset it every 400k cycles. A real recovery needs a
  clean program image, from the QSPI flash.

Limits: one workload; four targets, which are the architectural and ID-stage
state rather than every flip-flop; the simulator uses Ibex's flip-flop
register file where the FPGA uses LUTRAM; upsets in the FPGA's configuration
memory are not modelled (that needs the SEM IP on the board).

Files: `fault_injection/fi_C0.csv`, `fault_injection/fi_SecureIbex.csv`, one
row per fault. Reproduce: build the two simulators (`fusesoc ... --target=sim_fi
--SecureIbex=0|1`, see `doc/testing.md`) and run `util/fault_campaign.py`
(about 15 minutes per configuration on three cores).

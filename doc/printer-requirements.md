# Printer testbed requirements

**Status:** draft 1, 29 Dec 2026, for the printer's concept review. Owner:
Printer. Reviewers: Lead, Chip, Firmware, Vision.
**Change it** through a pull request, as for the interface spec.

This document says what the printer testbed must do, and how each
requirement will be shown to be met. It is the input to the CAD in Fusion and
to the bill of materials. It does not repeat what other documents already
fix:

| Document | Holds |
|---|---|
| [chip-printer-spec.md](chip-printer-spec.md) | The electrical interface: pins, signals, sensors, commands, telemetry, safety envelope |
| [printer-checklist.md](printer-checklist.md) | Each target value, how to measure it on the machine, and the measured result |
| [`data/printer_params.json`](../data/printer_params.json) | The values themselves, read by the firmware, the printer model and the CAD |
| [`cad/printer_skeleton.py`](../cad/printer_skeleton.py) | Builds the CAD skeleton in Fusion from those values: frame, gantry, bed, build volume, chamber, motors, cameras. It follows the trade studies' recommendations, which are still drafts: where they differ from a requirement here (motors inside, against PR-ARC-03), the trade study is what the CAD shows |
| The paper, section "A Microgravity-Representative Ground Testbed" | Why the machine is built this way |

Where a requirement has a value, it names the parameter in
`printer_params.json` instead of copying the number, so a change is made in
one place. `python3 util/check_printer_params.py` checks that the firmware
(`sw/c/printer/config.h`) and the printer model
(`dv/verilator/printer_model.sv`) agree with that file, and CI runs it;
`--list` prints every value.

## 1. Purpose and scope

The testbed is a fused-filament printer built from components so that the
SoC on the Boolean Board drives it directly: every motor, heater and sensor,
with no other controller in the loop. It prints in a closed chamber at low
pressure, without fans, so that heat leaves the part by conduction and
radiation as it would in orbit. It serves three purposes:

1. the fault-injection campaigns of RQ1 and RQ2 on a real print, with the
   chip controlling real hardware;
2. the layer inspection (RQ3), with real images of real defects;
3. the acceptance test the firmware already passes against the printer model
   (`util/run_printer_job.sh`), repeated on the machine.

It is not a flight design. Launch loads are assessed by analysis only
(PR-STR-02), and nothing here claims radiation tolerance for the printer.

The target is technology readiness level 4: the printer, the chip and the
firmware working together in the laboratory.

## 2. Conventions

- Requirement ids are `PR-<area>-<nn>`. An id is never reused; a deleted
  requirement keeps its row, marked *deleted*.
- **Shall** is a requirement; **should** is a goal; anything else is
  information.
- Verification: **T** test, **A** analysis, **I** inspection, **R** review of
  design. The checklist id, where there is one, says exactly how.
- **TBD**: a value still to be chosen, with its owner in section 11.
  **TBC**: a value chosen but still to be confirmed.

The structure follows the ECSS practice for technical requirements
(ECSS-E-ST-10-06C) and verification (ECSS-E-ST-10-02C), cut down to what a
laboratory testbed needs.

## 3. Architecture

| Id | Requirement | Why | Verify |
|---|---|---|---|
| PR-ARC-01 | The printer shall be fused-filament (material extrusion). | The only process family that places and holds material without gravity (paper, Table "Viability of Additive Process Families") | R |
| PR-ARC-02 | The motion shall be CoreXY, with both XY motors fixed to the frame. | Only belts cross into the chamber; the firmware and the motion block already assume it | R, T (checklist M10) |
| PR-ARC-03 | Every motor shall sit outside the chamber; the extruder shall feed through a Bowden tube. | Steppers rely on convection and lose continuous torque in vacuum | I |
| PR-ARC-04 | The printer shall have no fans. | No air to move at working pressure; bearings wear; fans add vibration to the clog-detection channels | I |
| PR-ARC-05 | The printer shall be driven only by the SoC, through the interface in chip-printer-spec.md. No other controller board shall be in the loop. | The experiments measure the chip | R |

## 4. Build volume and motion

| Id | Requirement | Value | Verify |
|---|---|---|---|
| PR-MOT-01 | The printer shall reach every point of the build volume from the home position. | `build_x`, `build_y`, `build_z` (120 × 120 × 100 mm) | T (M7) |
| PR-MOT-02 | The axes shall have the steps per millimetre the firmware uses, within 0.5 % over full travel. | `steps_mm_ab`, `steps_mm_z`, `steps_mm_e`; tolerance TBC | T (M1–M3) |
| PR-MOT-03 | The axes shall follow the firmware's speeds and accelerations without losing a step. | `max_speed_*`, `accel_*` | T (M5, M6) |
| PR-MOT-04 | Homing shall return the head to the same position. | Repeatability TBD, at least 0.1 mm (smaller than a camera pixel, 0.25 mm) | T |
| PR-MOT-05 | X, Y and Z shall each have a minimum endstop, normally closed to ground. | Spec 2.1 | T (M8) |
| PR-MOT-06 | The head shall be able to park outside the camera's view and lift clear of the part. | Park position in `sw/c/printer/config.h` | T |
| PR-MOT-07 | The printer should keep the head within 0.1 mm of where the firmware believes it is over a full job. | TBC; this is what the layer-shift check relies on | T |

## 5. Extrusion and feedstock

| Id | Requirement | Value | Verify |
|---|---|---|---|
| PR-EXT-01 | The printer shall print PLA, and should print PETG and ABS. | Working temperatures in checklist H5 | T |
| PR-EXT-02 | The filament path shall hold its tension without relying on gravity, whatever the printer's orientation. | — | T, in every orientation of PR-ENV-03 |
| PR-EXT-03 | The filament feed shall be measured independently of the extruder motor. | AS5600 encoder, spec 3 | T (S4) |
| PR-EXT-04 | The extrusion force shall be measured. | Load cell, spec 3 | T (S5) |
| PR-EXT-05 | The extruder shall not extrude below the minimum temperature. | `min_extrude_temp` | T (enforced by firmware) |

## 6. Thermal

| Id | Requirement | Value | Verify |
|---|---|---|---|
| PR-THM-01 | The hot end, bed and chamber walls shall each be heated and measured, and reach their working temperatures. | `hot_end_power`, `bed_power_warmup`, `chamber_wall_power_max`; working points in checklist H5 | T (H1–H3, H5) |
| PR-THM-02 | No heater shall be able to exceed its maximum temperature, with the firmware running or not. | `max_temp_*`; bimetallic cutout above each (H7) | T (H4, H7) |
| PR-THM-03 | Heat shall leave the part only by conduction into the bed and radiation to the walls. | — | R |
| PR-THM-04 | The hot end's heat shall be conducted off the moving carriage by one of the options in the paper's Table "Options for Removing Heat From the Moving Hot End". | Choice TBD (section 11, item 3) | A, T |
| PR-THM-05 | Multi-layer insulation shall surround the hot zone, and the hot parts shall stand off the frame on low-conductance standoffs (G10 or PEEK). | — | I |
| PR-THM-06 | The inner wall emissivity shall be known, since it sets the part's cooling. | TBD | T |
| PR-THM-07 | The cold side of the hot end's heat break shall be cooled by conduction, and stay below the filament's glass transition temperature with a margin through a whole print at working pressure. | Margin TBD per material (checklist H10). Without air the filament softens above the melt zone and jams. This is the risk when the cold side is not actively cooled; a water-cooled cold end ran over 4 h in vacuum without a failure | T (H10) |
| PR-THM-08 | Lowering a heater's set point shall not raise a fault or take the temperature below the new set point. | `setpoint_down_hot`, `setpoint_down_bed`, `setpoint_down_chamber`: the controller's reference falls no faster than these. In vacuum a dip on the hot end weakened the bond between layers | T (H9; in simulation, `util/run_printer_step.sh`) |

## 7. Chamber and vacuum

| Id | Requirement | Value | Verify |
|---|---|---|---|
| PR-VAC-01 | The chamber shall be closed, and hold its working pressure through a print with the pump off. | `chamber_pressure` (1 mbar) | T (C1, C2) |
| PR-VAC-02 | Every signal, power line and the filament shall cross the chamber wall through sealed feedthroughs. | Count from chip-printer-spec section 8 | I, T |
| PR-VAC-03 | Only belts and the Bowden tube shall cross into the chamber for motion. | TBC, conflicts with PR-ARC-03 (section 11, item 8) | I |
| PR-VAC-04 | Materials inside the chamber should be chosen for low outgassing. | Not characterized (paper, Limitations) | R |
| PR-VAC-05 | The chamber's pressure shall be measured by an electrical gauge throughout each print and logged with the telemetry. | A gauge with an analogue output on VAUX2, scaled to 0–1 V (spec 3); the dial gauge stays as a check | T (C4) |
| PR-VAC-06 | The chamber shall reach the lowest pressure of the sweep, so that the same job can be printed at ambient pressure, at working pressure and at that pressure. Below working pressure the pump may run during a print. | `chamber_pressure_min` (10⁻³ mbar). In PEEK the bond between layers was close to its best at 0.2 mbar and reached its maximum at 10⁻³–10⁻⁴ mbar, so 1 mbar alone may understate the effect | T (C3) |

## 8. Layer camera and inspection

| Id | Requirement | Value | Verify |
|---|---|---|---|
| PR-CAM-01 | The camera shall view the whole bed from above, as near perpendicular as the chamber allows, on a fixed mount. | Spec 3.1 | I (V2) |
| PR-CAM-02 | The resolution on the part shall be at least the target everywhere on the bed. | `cam_px_mm` (4 px/mm) | T (V1) |
| PR-CAM-03 | The top layer shall be in focus at every height of the build volume. | 0 to `build_z` | T (V3) |
| PR-CAM-04 | The part shall be lit only by the LED ring, the same for every capture. | — | T (V4) |
| PR-CAM-05 | The bed shall carry a calibration grid, imaged once after the camera is mounted. | — | I (V5) |
| PR-CAM-06 | If the camera sits outside the chamber, it shall see through a window that does not fog or move. | Design choice TBD (section 11, item 4) | R, T |

## 9. Structure

| Id | Requirement | Value | Verify |
|---|---|---|---|
| PR-STR-01 | The frame shall be stiff enough that printing at full speed and acceleration does not move the head off its path by more than PR-MOT-07 allows. | — | A (Fusion simulation), T |
| PR-STR-02 | The frame shall be assessed against launch loads by analysis. | Load case TBD (section 11, item 5) | A |
| PR-STR-03 | The part shall be held on the bed, and released and removed deliberately; nothing may rely on its weight. | — | R, T |
| PR-STR-04 | The printer shall work in every orientation listed in PR-ENV-03. | — | T |

## 10. Electrical, safety and environment

| Id | Requirement | Value | Verify |
|---|---|---|---|
| PR-ELE-01 | The printer shall meet the electrical interface in chip-printer-spec.md, sections 1–3 and 8. | — | T (bring-up, one signal at a time) |
| PR-ELE-02 | The printer's 24 V supply and the controller shall share only a signal ground, through opto-isolators. | Spec 1 | I, T |
| PR-SAF-01 | An emergency stop shall cut the heater supply in hardware. | Spec 5 | T (H8) |
| PR-SAF-02 | Every protection in the spec's safety envelope (section 5) shall be wired and tested before the first print with heat. | Watchdog timeouts `heater_wdt_timeout`, `system_wdt_timeout` | T (R1–R3) |
| PR-ENV-01 | The printer shall work in laboratory air, for bring-up, and at working pressure. | — | T |
| PR-ENV-02 | The printer shall fit through a standard laboratory door and on one bench. | Envelope TBD | I |
| PR-ENV-03 | The printer shall print upright and on its side, to check that nothing depends on gravity's direction. | Orientations TBD | T |
| PR-ACC-01 | The machine shall pass the four-layer job that the firmware passes against the printer model (`sw/c/printer/jobs/sil_job.gcode`): every layer inspected and judged good, nothing lost. | — | T |
| PR-ACC-02 | Specimens for strength across the layers shall be printed at ambient pressure, at `chamber_pressure` and at `chamber_pressure_min`, from one filament lot with the same recorded settings, and tested. | Checklist P1 | T |

## 11. Open items

| # | Item | Owner | Due |
|---|---|---|---|
| 1 | *Closed 29 Dec 2026.* Z and E limits disagreed: the spec and checklist gave Z 5 mm/s and 100 mm/s², E 25 mm/s; the firmware used Z 10 mm/s and 200 mm/s², E 30 mm/s. The firmware values were kept. | Printer, Firmware | Done |
| 2 | Tolerances for PR-MOT-02, PR-MOT-04 and PR-MOT-07. Options and a recommendation: [trade-study-02-tolerances.md](trade-study-02-tolerances.md). | Printer, Vision | Concept review |
| 3 | Hot-end heat path (PR-THM-04): strap, heat pipe or fluid loop, from conductance modelling and drag on a one-axis rig. The chosen path must also keep the heat break's cold side cool enough for PR-THM-07. Options and a recommendation: [trade-study-03-hot-end-heat.md](trade-study-03-hot-end-heat.md). | Printer | Before fabrication |
| 4 | Camera inside the chamber, or outside behind a window (PR-CAM-06). Options and a recommendation: [trade-study-04-camera.md](trade-study-04-camera.md). | Printer, Vision | Concept review |
| 5 | Launch load case for PR-STR-02. Options and a recommendation: [trade-study-05-launch-loads.md](trade-study-05-launch-loads.md). | Printer | Preliminary design review |
| 6 | Envelope, mass and power budget of the whole machine (PR-ENV-02). Budgets and a recommendation: [trade-study-06-budgets.md](trade-study-06-budgets.md). | Printer | Preliminary design review |
| 7 | Orientations for PR-ENV-03. The paper says upright, on the side and inverted; PR-ENV-03 leaves out inverted. Options and a recommendation: [trade-study-07-orientations.md](trade-study-07-orientations.md). | Lead | Preliminary design review |
| 8 | PR-ARC-03 and PR-VAC-03 conflict. With every motor outside, the A, B and Z shafts must cross the wall, and a belt cannot pass through a sealed wall. Choose sealed rotary feedthroughs (magnetically coupled, for example) or motors inside in sealed cans, then reword PR-VAC-03. The CAD skeleton shows the shafts crossing the lid and the floor. Options and a recommendation: [trade-study-01-motors.md](trade-study-01-motors.md). | Printer | Concept review |

## 12. Reviews

| Review | When | Passes when |
|---|---|---|
| Concept review | Before CAD detail | This document agreed, items 2, 4 and 8 closed, the CAD skeleton (frame, gantry, chamber outline) built from `printer_params.json` |
| Preliminary design review | Before ordering parts | Every requirement has a design answer; items 3, 5, 6 and 7 closed; bill of materials and budgets |
| Critical design review | Before fabrication | Drawings, Fusion stress and thermal analysis for PR-STR-01 and PR-THM-04, and a verification plan for each T row |
| Acceptance | After build | PR-ACC-01 passes on the machine, and the checklist is filled in |

## 13. Change log

| Date | Change |
|---|---|
| 29 Dec 2026 | Draft 1, from the interface spec, the checklist and the paper's testbed section. Values moved into `data/printer_params.json`. Open item 1 closed: the firmware's Z and E limits kept. |
| 29 Dec 2026 | CAD skeleton built in Fusion from `printer_params.json` (`cad/printer_skeleton.py`). Open item 8 added: PR-ARC-03 and PR-VAC-03 conflict. |
| 29 Dec 2026 | From the published vacuum-printing results: PR-THM-07 (heat break cooled by conduction), PR-THM-08 (lowering a set point without a dip), PR-VAC-05 now an electrical gauge, PR-VAC-06 (sweep down to 10⁻³ mbar) and PR-ACC-02 (strength across the layers at three pressures). |
| 29 Dec 2026 | Trade studies 02–07 drafted for open items 2–7, and trade study 01 revised (motors cooled on the hot end's fluid loop). PR-THM-07 and PR-VAC-06 rationales corrected against the published results. The requirements themselves change only when each study is agreed. |
| 30 Dec 2026 | CAD skeleton updated to the trade studies' recommendations (saved in Fusion as "Printer skeleton (trade studies)"; the first skeleton kept): A, B and Z motors inside on cold blocks, chamber 386 mm tall, ribs, a 40 mm class viewport, feedthroughs, thermal camera and LED ring inside, launch locks. |

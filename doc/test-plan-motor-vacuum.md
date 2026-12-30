# Test plan: a stepper motor in vacuum

**Status:** draft, 31 Dec 2026. Owner: Printer (to confirm). Decides
[trade study 01](trade-study-01-motors.md), section 5: whether the A and B
motors can sit inside the chamber, cooled by conduction (option C), or must
stay outside behind magnetic feedthroughs (option A).

**Values marked TBD** depend on the motor and parts chosen and are to be
filled in from their datasheets before the test. Nothing here assumes a
particular motor.

## 1. What the test decides

Trade study 01 recommends option C if one motor passes this test: a NEMA 17,
prepared for vacuum, on its planned bracket and cold block, at the sweep's
lowest pressure (10⁻³ mbar, PR-VAC-06), with the chamber wall at its working
60 °C (checklist H5). It runs at the planned current on moves like a print for
4 h. Two things are measured:

- **Missed steps.** Any at all fails the test. They would show that the motor
  lost torque as it warmed, the risk option C carries.
- **Case temperature.** It must stay below the motor's rated temperature with
  a margin.

If the motor passes, C is chosen. If it fails, A is chosen for motors A and B,
and quotes are requested (trade study 01, section 5).

The test does not cover outgassing: the motor's contribution to
contamination is handled by the grease and insulation choice in trade study
01. It does not cover Z, which moves slowly and tolerates 4.5° of twist. It
does not cover launch loads.

## 2. Method in short

The printer firmware on the Boolean Board drives the motor and reads every
sensor, so no other data logger is needed:

| Quantity | Read by | Logged as |
|---|---|---|
| Motor case temperature | both MAX6675 thermocouples (CS0, CS1), side by side on the case | T record, `hotend_c` |
| Cold block temperature | the bed NTC thermistor (VAUX0), on the cold block | T record, `bed_c` |
| Chamber wall temperature | the chamber NTC thermistor (VAUX8), on the wall | T record, `chamber_c` |
| Chamber pressure | the electrical gauge on VAUX2 (checklist C4) | T record, `pressure_code` (raw) |
| Missed steps | the X endstop, at each homing | H record (below) |

**Missed steps from the H record.** At each homing the firmware reports where
the endstop triggered, in the coordinates it held before that homing
(chip-printer-spec section 6). After a homing the trigger point is 0. So on
the next homing, the value is how far the motor has drifted from where the
firmware put it: the steps lost or gained in between, within the endstop's
repeatability. A motor that loses synchronism slips by whole steps. At 16
microsteps (80 microsteps/mm on a 40 mm pulley), one full step is 16
microsteps, 0.2 mm. The test homes X five times first, to measure the
endstop's repeatability, and then once an hour and at the end.

`util/motor_vacuum_test.py` sends the sequence over the UART and writes the
logs (through `util/printer_host.py`), then evaluates them. The same
sequence, shortened, runs in simulation against the printer model set up as
this rig (`bash util/run_printer_motor.sh`, in CI). There it shows that the
firmware completes the sequence with only the X endstop fitted. With the
model's `x_skip` fault, the H records show the lost steps.

## 3. Equipment

| Item | What | Status |
|---|---|---|
| Chamber | The test chamber, reaching 10⁻³ mbar (PR-VAC-06), with an electrical feedthrough for 16 conductors or more | TBD: which chamber |
| Pump | Able to hold 10⁻³ mbar with the motor running; it may run during the test (PR-VAC-06) | TBD |
| Pressure gauge | Electrical output on VAUX2, scaled to 0–1 V; its code-to-mbar curve recorded (checklist C4). The dial gauge as a check | TBD: part |
| Wall heating | Holds the wall at 60 °C: the chamber's own heater, or the printer's chamber heater on its PWM channel with `M141 S60` | TBD |
| Motor | One NEMA 17 of the type planned for A and B, prepared for vacuum: bearings relubricated with a vacuum grease, insulation and varnish with a known outgassing record (trade study 01, section 5). Rated case or winding temperature from its datasheet | TBD: part, rated temperature |
| Bracket and cold block | The planned aluminium bracket, bolted to a cold block on the planned fluid loop (trade study 03), with the planned interface (paste or pad) | TBD: drawings |
| Fluid loop | The chiller outside the chamber at its planned set point (20 °C sink assumed in trade study 03) | TBD |
| Load | A short belt drive like the A or B run: GT2 pulley, a carriage of 1 kg moving mass (trade study 01, section 2, assumed until the CAD carries masses) on a rail with at least 100 mm of travel | TBD |
| Endstop | The planned X endstop switch (normally closed to ground, spec section 2.1), at the carriage's minimum | |
| Driver | TMC2209 on motion channel 0 (motor A: STEP R4, DIR T3), current set by its reference voltage to the planned current, about 30 % of rated (trade study 01, section 4) | TBD: current |
| Thermocouples | Two type K, for the two MAX6675 | |
| Thermistors | Two 100 k NTC, B 3950 (as in the printer model), on the cold block and the wall | |
| Controller | Boolean Board with the printer firmware (`sw/c/printer`, the `printer` build) and any bitstream of the ladder; the laptop with `util/motor_vacuum_test.py` and pyserial | |

## 4. Set-up

1. **Motor.** Prepare it for vacuum (section 3). Weigh it and note its part
   number, winding resistance and rated current.
2. **Mount.** Bolt the motor to the bracket and the bracket to the cold block
   with the planned interface and torques. Note them.
3. **Case thermocouples.** Fix both tips side by side, within 5 mm of each
   other, on the motor's rear end cap (the face away from the bracket, the
   warmest). Use thermal paste under one piece of polyimide tape, or a
   vacuum-rated epoxy. The firmware faults if the two differ by more than
   10 °C (spec section 3), so they must read the same spot.
4. **Thermistors.** Fix the bed thermistor on the cold block next to the
   bracket and the chamber thermistor on the inside of the wall. Set the
   thermal interlock windows (checklist S7) so that the cold block's
   temperature is inside the bed window.
5. **Load and endstop.** Fit the pulley, belt and carriage, and the X endstop
   at the carriage's minimum. Check the travel is free over the full
   `--travel`.
6. **Wiring.** Connect the motor to driver channel 0 (motor A). Leave
   channels 1–3 without motors. Connect the X endstop. Leave the Y and Z
   endstop inputs open: they then read triggered, which lets `G28` home them
   at once (the firmware homes all three axes before it allows a move).
   Connect no heater except, if it is used, the chamber heater.
7. **Direction.** At ambient pressure, `G28` must move the carriage towards
   the endstop. If it moves away, swap one motor coil pair (checklist M10).

The rig moves only X. With motor B absent, an X move turns motor A as it
would in the printer.

## 5. Procedure

Record every run on the sheet in section 8.

1. **Dry run at ambient pressure, 30 minutes.** It checks the wiring, the
   repeatability of the endstop and that both thermocouples agree:

   ```
   python util/motor_vacuum_test.py run COM5 --hours 0.5 --check-min 10 --log logs/motor-ambient
   ```

   The baseline spread must be at most 4 microsteps (section 6). If it is
   not, improve the endstop (rigid mount, slower approach) before going on.
   Note the case temperature rise: in air it is the reference that the
   vacuum run is compared with.
2. **Pump down** to 10⁻³ mbar or below. Bring the wall to 60 °C and start the
   fluid loop at its set point. Wait until the wall and the cold block are
   steady: each changing by less than 1 °C/h. Record the pressure.
3. **The run, 4 hours:**

   ```
   python util/motor_vacuum_test.py run COM5 --log logs/motor-vac-1
   ```

   Add `--wall-c 60` if the printer's chamber heater holds the wall. The
   script prints a line per layer with the case, cold block and wall
   temperatures and the pressure code. Do not change the driver current
   during the run.
4. **Torque check, at the end, automatic.** The script runs 50 moves over the
   whole travel at the firmware's maximum feed (100 mm/s) and acceleration
   (1,000 mm/s²) with the motor at its hottest, then homes X once more.
5. **Torque margin, optional.** With the motor still hot, lower the driver
   current in steps of 10 % and run only the torque check at each step:

   ```
   python util/motor_vacuum_test.py run COM5 --hours 0 --log logs/motor-vac-i70
   ```

   The lowest current that still passes, against the planned current, gives
   the torque margin. Return the current to its planned value afterwards.
6. **Evaluate:**

   ```
   python util/motor_vacuum_test.py check logs/motor-vac-1 --case-limit <rated C> --margin <C>
   ```

   It writes `summary.txt` next to the logs. Without `--case-limit` and
   `--margin` the temperature verdict is left open (TBD).
7. **Vent and inspect.** Check the motor and the grease for leaks, discoloured
   varnish or a smell. Photograph the motor, the thermocouple placement and
   the mount.

To see the sequence before a run, use `python util/motor_vacuum_test.py plan`.
Ctrl-C sends `M112`. The stop button on the printer is the immediate stop.

## 6. Pass and fail

| Criterion | Pass | Source |
|---|---|---|
| Endstop repeatability (test validity) | The five baseline homings spread by at most 4 microsteps (0.05 mm, a quarter of a full step) | So that one lost full step (16 microsteps) cannot hide in the scatter |
| Missed steps | Every homing after the baseline, the hourly ones and the one after the torque check, within 8 microsteps (half a full step, 0.1 mm) of the baseline's median | Trade study 01, section 5: no missed steps |
| Case temperature | The worst case below the rated temperature less the margin. Worst case: the highest reading, or the fitted steady state if the case was still warming over the last hour (more than 1 °C/h) | Trade study 01, section 5; rated temperature and margin TBD from the datasheet |
| Pressure | At or below 10⁻³ mbar for the whole run (`--pressure-range` with the gauge codes from checklist C4) | PR-VAC-06 |
| Firmware | No F record and no `error` answer | |

**Steady state.** A reading is taken as steady when the case changes by less
than 1 °C/h over the last hour. That is the plateau criterion NASA Langley
uses for thermal vacuum tests [1]. Thermal balance tests, which correlate
thermal models, use stricter limits: 0.2 °C/h over 5 h in MIL-STD-1540E and
down to 0.05 °C/h at NASA Goddard [2]. Those limits are not needed for a
pass or fail with a margin. The error in taking a reading as steady is about
the time constant times the rate (Tss − T ≈ τ·dT/dt, [2], [3]). If the case
has not settled after 4 h, the script fits a first-order warming curve to the
case temperature. It then uses the fitted steady state as the worst case, the
extrapolation that Rickman and Ungar describe [3]. If the fit is poor, or the
steady state is close to the limit, extend the run instead.

**Fail:** choose option A for motors A and B and get quotes (trade study 01,
section 5). If only the margin is short, a lower current is the first thing
to try: the torque check shows whether the load allows it.

## 7. After the test

If C passes, trade study 01 section 6 lists what changes: PR-ARC-03 and
PR-VAC-03, a motor case temperature check in spec section 5 with its sensor in
section 3, the paper's testbed section and the CAD. Put the measured case
rise in trade study 01, section 4, in place of the estimate.

## 8. Record sheet

| Field | Value |
|---|---|
| Date, operator | |
| Motor part number, serial, mass | |
| Winding resistance, rated current, rated temperature (datasheet) | |
| Preparation (grease, insulation) | |
| Bracket interface and bolt torques | |
| Driver current set (A rms) and reference voltage | |
| Moving mass, travel (`--travel`) | |
| Thermocouple placement (photo) | |
| Fluid loop set point and flow | |
| Pressure at start, end (gauge code and dial gauge) | |
| Wall temperature at start | |
| Baseline spread (microsteps) | |
| Steps at each check, torque check | |
| Case: maximum, last hour mean, rate, fitted steady state | |
| Case above the cold block at the end | |
| Torque margin (lowest passing current) | |
| Inspection after venting | |
| Verdict (`summary.txt`), log directory | |

## 9. Sources

1. B. D. Killough, "NASA LaRC Thermal Testing Philosophy," TFAWS 2003
   thermal testing panel. "Start TVAC plateau when temperatures are within
   2 C of target and vary less than 1 C per hour"; a thermal balance plateau,
   "stable within 0.5 C per hour over a minimum of a one hour period".
   https://tfaws.nasa.gov/TFAWS03/Thermal_Testing_Panel_Discussion/TFAWS03_Thermal_Panel_Summary_LARC.pdf
2. J. W. Welch, "Assessment of Thermal Balance Test Criteria Requirements on
   Test Objectives and Thermal Design," ICES-2016-006, 46th International
   Conference on Environmental Systems, Vienna, 2016. Table 1 compares the
   stabilization criteria of MIL-STD-1540E, NASA, ESA and JPL.
   https://s3vi.ndc.nasa.gov/ssri-kb/static/resources/ICES_2016_6.pdf
3. S. L. Rickman and E. K. Ungar, "A Physics-Based Temperature Stabilization
   Criterion for Thermal Testing," 25th Aerospace Testing Seminar, Manhattan
   Beach, CA, 2009. NTRS 20090037689.
   https://ntrs.nasa.gov/citations/20090037689

## Document changes

| Date | Change |
|---|---|
| 31 Dec 2026 | First draft: rig, procedure, criteria, record sheet; the H record added to the firmware for it, and the rig in the printer model (`+printer_rig`). |

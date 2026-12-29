# Printer values to confirm on the machine

**For:** the printer team, once the machine is assembled.
**Why:** every mechanical, thermal and sensor value in
[chip-printer-spec.md](chip-printer-spec.md) marked *(target)* was chosen on
20 Nov 2026 before the printer existed. The chip and firmware are built
around them. Each one needs to be confirmed on the real machine, or replaced
with the measured value.

**How to use it:** fill in the last two columns as you go. If a value
changes, change it in the spec as well (by pull request) and tell the
firmware owner; the "Used by" column says what depends on it. Leave a row
blank rather than guess.

## Motion

| # | Value | Target | Used by | How to check | Measured / decided | Who, date |
|---|---|---|---|---|---|---|
| M1 | Steps per mm, A and B | 80 | Firmware move planner | Command a 100 mm X move, measure the carriage travel | | |
| M2 | Steps per mm, Z | 400 | Firmware | 10 mm Z move, dial gauge or calipers | | |
| M3 | Steps per mm of filament, E | 93 | Firmware | Mark filament 120 mm above the inlet, extrude 100 mm, measure what is left | | |
| M4 | Microstepping | 16 (MS1, MS2 high) | Firmware, M1–M3 | Check the jumpers or straps on each TMC2209 | | |
| M5 | Maximum speed, XY / Z / E | 100 / 10 / 30 mm/s | Firmware limits | Raise speed until steps are lost, keep a margin | | |
| M6 | Maximum acceleration, XY / Z | 1,000 / 200 mm/s² | Firmware limits | As M5 | | |
| M7 | Build volume and soft limits | 120 × 120 × 100 mm | Firmware soft limits | Home, then jog to each limit inside the chamber | | |
| M8 | Endstop wiring | Normally closed to ground; reads triggered when open | Motion `CONFIG` (active high) | Read the motion ENDSTOP register with each switch pressed and with its wire unplugged | | |
| M9 | Driver enable | One shared pin, active low | Motion `ENABLE` bit 0 | Motors hold torque only when enabled | | |
| M10 | CoreXY direction | A = X + Y, B = X − Y | Firmware | A +X move goes +X; swap motor wires or the sign if not | | |

## Heaters

| # | Value | Target | Used by | How to check | Measured / decided | Who, date |
|---|---|---|---|---|---|---|
| H1 | Hot end power and switch | 40 W, MOSFET | PWM channel 12 | Current at 24 V | | |
| H2 | Bed power and switch | 40 W hold in vacuum, about 360 W warm-up, SSR | PWM channel 13 | Current at 24 V, in air and under vacuum | | |
| H3 | Chamber wall power and switch | 25–80 W, SSR | PWM channel 14 | Current at 24 V | | |
| H4 | Maximum temperature, hot end / bed / chamber | 260 / 100 / 70 °C | Firmware cut-off; interlock windows (S7) | Against the parts' ratings | | |
| H5 | Working temperatures | 240 / 60 / 60 °C | Firmware set points | From the material's print settings | | |
| H6 | Control rates | PID at 4 Hz (hot end), 1 Hz (bed, chamber); PWM 10 Hz | Firmware, PWM prescaler | Tune the PID on the machine; record the gains here | | |
| H7 | Bimetallic cutout temperature | Above H4 for each heater | Hardware, in series with the supply | Part rating; check it opens | | |
| H8 | Emergency stop | Cuts the heater supply | Hardware | Press it while heating | | |
| H9 | Set-point fall rate, hot end / bed / chamber | 1.2 / 0.1 / 0.01 °C/s | Firmware `DOWN_*_CS` (PR-THM-08) | At working pressure, let each heater cool freely from its working temperature and record its rate; set the fall rate below it. Then lower each set point by 20 °C: no fault, and no dip below the new set point | | |
| H10 | Heat-break cold side | Below the filament's glass transition, margin TBD | Hot end heat path (PR-THM-07, open item 3) | Thermocouple on the cold side through a 4 h print at working pressure, for each material | | |

## Sensors

| # | Value | Target | Used by | How to check | Measured / decided | Who, date |
|---|---|---|---|---|---|---|
| S1 | Thermocouples agree | Within 10 °C | Firmware fault | Both MAX6675 at 25 °C and at 240 °C | | |
| S2 | Bed and chamber thermistor circuit | NTC, scaled to 0–1 V at the XADC | VAUX0, VAUX8 | Record the part number, divider and the voltage at 25 °C | | |
| S3 | Thermistor open and short | Open or short reads near a rail | Interlock window (S7) | Unplug and short each one; read LAST in the interlock | | |
| S4 | Filament feed fault | Feed differs from commanded E by more than 15 % over 5 mm | Firmware | Hold the filament back during an extrude | | |
| S5 | Clog fault | Force more than 3 × its running median | Firmware | Extrude cold, or block the nozzle, and log the force | | |
| S6 | MQ-135 scaling | 0–5 V divided 5:1 to 1 V; fault at 2 × the start reading | VAUX9, firmware | Voltage at the XADC pin in clean air | | |
| S7 | Thermal interlock windows | Bed and chamber: any reading away from the rails (codes 64–4031); die: −40 to 85 °C | `thermal_guard`, set by firmware before arming | From S2: the codes for 0 °C and H4 + 10 °C on each thermistor. These become LO and HI | | |
| S8 | Piezo bias | 0.5 V | VAUX1 | Voltage at the XADC pin, idle | | |
| S9 | Sensor rates | As in spec section 3 | Firmware schedule | Confirm each part reaches its rate | | |

## Layer camera

From spec section 3.1. Set these when the camera is mounted, before any
inspection images are collected: images taken before a change to the mount,
lens or lighting cannot be used for training.

| # | Value | Target | Used by | How to check | Measured / decided | Who, date |
|---|---|---|---|---|---|---|
| V1 | Resolution on the part | At least 4 px/mm over the whole 120 × 120 mm bed in the full 640×480 view | Inspection model, window placement | Image a ruler or the calibration grid at bed level and at 100 mm; count pixels per mm in each corner | | |
| V2 | View angle | From above, as near perpendicular as the chamber allows | Window placement, classical layer-shift check | Record the mount position and the angle to the bed normal | | |
| V3 | Focus | Sharp from 0 to 100 mm above the bed | Inspection model | Image a 0.4 mm line at bed level and at 100 mm; both must stay sharp | | |
| V4 | Lighting | LED ring only, the same for every capture | Inspection model (fixed normalization) | Capture with the chamber closed and the ring at its working duty; record the duty | | |
| V5 | Calibration grid | A grid on the bed, imaged once after mounting | Firmware: bed mm to sensor pixels | Store the grid image with the mount record; redo after any change to V1–V4 | | |

## Safety and recovery

| # | Value | Target | Used by | How to check | Measured / decided | Who, date |
|---|---|---|---|---|---|---|
| R1 | Heater watchdog timeout | 1 s | `watchdog`, firmware | Long enough for the slowest control loop, short enough for H4 | | |
| R2 | Interlock stale limit and filter | 100 ms; 3 samples in a row | `thermal_guard` | No trips over a full print with the heaters on | | |
| R3 | System watchdog timeout | 2 s | `sys_wdt`, firmware | Longest gap between kicks during a print, with margin | | |
| R4 | Retries per layer before pausing | 3 | Firmware | Agree with the inspection owner | | |

## Chamber

| # | Value | Target | Used by | How to check | Measured / decided | Who, date |
|---|---|---|---|---|---|---|
| C1 | Working pressure | 1 mbar, pump off while printing | Thermal design (no fans) | Electrical gauge through the print; dial gauge at the start and end | | |
| C2 | Pressure rise during a print | Small enough to leave the pump off | Spec section 7, item 7 | Electrical gauge over a long print | | |
| C3 | Lowest pressure of the sweep | 10⁻³ mbar | Pressure sweep (PR-VAC-06, PR-ACC-02) | Pump down with the printer cold, then with the heaters at working temperature; record the lowest steady reading | | |
| C4 | Pressure gauge on VAUX2 | Its output scaled to 0–1 V; the code-to-mbar curve recorded | Telemetry T record (raw code), host | Record the gauge's part number and divider; compare its reading with the dial gauge at ambient and at 1 mbar | | |

## Process tests

| # | Value | Target | Used by | How to check | Measured / decided | Who, date |
|---|---|---|---|---|---|---|
| P1 | Strength across the layers at three pressures | Ambient, 1 mbar and the C3 pressure | PR-ACC-02; the paper's representativeness claim | Print upright tensile specimens (load across the layers) at each pressure, from one filament lot with the same recorded settings; test them and record the strengths | | |

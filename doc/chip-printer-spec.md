# Chip-to-printer interface specification

**Status:** draft for the month-2 gate (30 Nov 2026). Owner: Lead and
integration. Reviewers: Chip, Firmware, Printer.
**Values:** the printer has not been built yet, so the mechanical and thermal
values below were chosen on 20 Nov as design targets. Each is marked
*(target)* and is to be confirmed or calibrated on the machine. Everything
else is what the chip already does.

This document is the contract between the SoC on the Boolean Board and the
printer: what the chip commands, what it reads back, and which limits are
enforced where. The bus and register details are in
[bus-and-memory-map.md](bus-and-memory-map.md). Change this file through a
pull request, so every team sees the change.

## 1. Boundary

```
 laptop ──UART 115200──▶ SoC (Boolean Board) ──pins──▶ drivers, heaters
        ◀──telemetry────                    ◀──pins─── sensors, endstops
```

- **Host link:** UART at 115,200 baud, 8N1, USB port "PROG UART". It carries
  the print job in and telemetry out (sections 4 and 6).
- **Printer side:** 3.3 V logic on the Pmod connectors. Anything at 5 V or
  above goes through a level shifter or opto-isolator on the printer side.
- **Two power domains.** The controller (domain A) and the printer's 24 V
  supply (domain B) share only a signal ground through the opto-isolators. No
  printer supply is ever wired to a Pmod.

## 2. Actuators (chip to printer)

### 2.1 Motion

Hardware: `motion` block at `0x1000_6000`, four channels. Drivers are TMC2209
on NEMA17 motors (proposal bill of materials).

| Channel | Motor | STEP pin | DIR pin | Notes |
|---|---|---|---|---|
| 0 | CoreXY motor A | R4 | T3 | |
| 1 | CoreXY motor B | N5 | N4 | |
| 2 | Z | L5 | M4 | |
| 3 | Extruder (E) | K4 | L4 | Bowden, motor outside the chamber |

All on PMODD under the pin plan (section 8). The frame is CoreXY, so channels 0 and 1 are motors, not X and Y. Firmware
converts: A = X + Y, B = X − Y.

What the hardware guarantees:

- STEP high for 2.5 µs; at least 5 µs between steps (200 k steps/s per
  channel). TMC2209 needs 100 ns, so this has a wide margin.
- DIR changes only while STEP is low, and at least 2.5 µs before the next
  step.
- Moves are queued as segments (count, first interval, interval change per
  step), so speed and linear acceleration are exact to the 20 ns clock.
  Channels queued together start on the same clock.
- An endstop stops its axis in hardware and empties its queue, without
  firmware. Moving away from a triggered endstop is allowed. With the motion
  block in CoreXY mode (MODE bit 0), the X and Y endstops each stop both
  motors A and B, on the first step that takes X or Y past where the endstop
  triggered; a move along the wall is allowed.

Mechanics (target):

| Item | Value |
|---|---|
| Steps per mm, A/B | 80 (GT2 belt, 20-tooth pulley, 1.8° motor, 16 microsteps) |
| Steps per mm, Z | 400 (T8 lead screw, 8 mm lead, 16 microsteps) |
| Steps per mm of filament, E | 93 (direct gear, 16 microsteps); calibrate |
| Microstepping | 16, set by the TMC2209 MS1/MS2 pins (both high); no driver UART, which saves pins |
| Maximum speed / acceleration | XY 100 mm/s, 1,000 mm/s²; Z 10 mm/s, 200 mm/s²; E 30 mm/s |
| Build volume and soft limits | 120 × 120 × 100 mm; confirm against the chamber |
| Endstops | X, Y and Z minimum; mechanical switches, normally closed to ground, so a broken wire reads as triggered (`CONFIG` active high) |
| Driver enable | One shared pin, active low (`ENABLE` bit 0) |

At 100 mm/s a CoreXY motor steps at most 16 k steps/s, well inside the
200 k steps/s the block allows.

### 2.2 Heaters

Hardware: `pwm` block at `0x1000_5000`. Each heater is switched by a MOSFET or
solid-state relay behind an opto-isolator, in series with the hardware
thermal cutout and emergency stop (section 5).

| Heater | Power | Switch | PWM channel | Pin |
|---|---|---|---|---|
| Hot end | 40 W | MOSFET | 12 | J4 (M14) |
| Bed | 40 W hold in vacuum (100 W in air), ~360 W warm-up | SSR | 13 | J5 (M16) |
| Chamber walls | 25–80 W | SSR | 14 | J6 (L15) |

Heater channels are held off in hardware unless the heater watchdog is armed
(section 5).

| Item | Value (target) |
|---|---|
| Maximum temperature, hot end / bed / chamber | 260 / 100 / 70 °C; hot end rated 300 °C. Working points 240 / 60 / 60 °C |
| Control | PID, at 4 Hz for the hot end (the thermocouple rate) and 1 Hz for bed and chamber; PWM at 10 Hz |

### 2.3 Other outputs

| Output | Interface | Pin |
|---|---|---|
| LED ring for the camera | PWM channel 15 | J7 (L16) |
| Vacuum pump | **not** controlled by the chip; manual, off while printing | — |

There are no fans: the chamber runs at 1 mbar.

## 3. Sensors (printer to chip)

| Quantity | Part | Interface | Address / select | Rate | Valid range | Fault if |
|---|---|---|---|---|---|---|
| Nozzle temperature | 2 × MAX6675 thermocouple | SPI, read-only | CS0, CS1 | 4 Hz (conversion ~0.2 s) | 0–1023 °C | open thermocouple bit set; the two disagree by > 10 °C |
| Bed and chamber temperature | NTC thermistors | XADC aux inputs | VAUX0 bed, VAUX8 chamber | 10 Hz | 0–150 °C | open or short circuit |
| Layer thermal image | MLX90640, 32 × 24 | I²C | 0x33 | once per layer | −40–300 °C | no ACK; frame CRC/status bad |
| Layer image | OV7670, 320 × 240 grey | parallel (PMODC) + SCCB on I²C | 0x21 | once per layer | — | frame timeout |
| Filament feed | AS5600 magnetic encoder | I²C | 0x36 | 100 Hz | 12-bit angle | feed differs from commanded E by > 15 % over 5 mm |
| Extrusion force | 1 kg load cell + HX711 | 2-wire (clock, data), GPIO | B16, A16 | 80 Hz | 0–1 kg | force > 3 × its running median (clog) |
| Vibration | ADXL345 | I²C | 0x53 | 400 Hz in bursts during a layer | ±16 g | — |
| Acoustic | piezo contact disc | XADC aux input | VAUX1 | 10 kHz in bursts | 0–1 V, biased 0.5 V | — |
| Chamber humidity, gas temperature | BME280 | I²C | 0x76 | 1 Hz | — | — |
| Off-gassing | MQ-135 | XADC aux input | VAUX9 | 1 Hz | 0–1 V after a 5:1 divider | 2 × the reading at print start |
| Chamber pressure | gauge with an analogue output (Pirani type, to reach 10⁻³ mbar), scaled to 0–1 V; the dial gauge stays as a check | XADC aux input | VAUX2 | 1 Hz, raw code in the T record | 10⁻³–1000 mbar | — |
| Controller power | INA226 | I²C | 0x40 | 10 Hz | — | — |
| Die temperature, FPGA supplies | XADC internal | — | — | continuous | 1.0 V / 1.8 V ± 5 % | out of range |

I²C runs at 400 kHz on one bus (section 8), shared with the camera's SCCB. The addresses above do not
clash. The BME280 cannot read 1 mbar (its range starts at 300 hPa), so chamber
pressure needs its own gauge; see 7.7.

### 3.1 Layer camera: resolution and windowed capture

The layer inspection ([model-architecture.md](model-architecture.md)) is
limited by how many pixels fall on each millimetre of the part. A 320×240
image of the whole 120 × 120 mm bed gives about 2 px/mm, so a 0.4 mm
extrusion line is about one pixel wide and stringing is below one pixel.
The chip therefore captures a **320×240 window cut from the OV7670's full
640×480 sensor**, placed over the current layer's bounding box (known from
the G-code), and takes several windows in turn for a large part. The frame
buffer holds one window, which is processed before the next is captured.

What this asks of the printer (target):

| Item | Value (target) |
|---|---|
| Resolution on the part | At least 4 px/mm everywhere on the build area: the full 640×480 sensor view frames the 120 × 120 mm bed, with its 480-pixel side across 120 mm |
| One window | 320×240 pixels, about 80 × 60 mm of the bed |
| View | From above, as near perpendicular to the bed as the chamber allows; fixed mount, so the window can be placed from G-code coordinates after a one-off calibration |
| Focus | Sharp on the top layer from 0 to 100 mm above the bed (the build height), at the working aperture |
| Lighting | The LED ring (PWM channel 15), the same for every capture; no other light reaching the part |
| Calibration | A printed or engraved grid on the bed, imaged once after mounting, so firmware can map bed millimetres to sensor pixels |

The capture block already crops. Setting the sensor's window registers
(HSTART, HSTOP, VSTRT, VSTOP at VGA) is still to be tried on a real camera
(item 9 below).

## 4. Commands from the host

The print job arrives as a small G-code subset, one command per line, ASCII,
terminated by `\n`. The chip answers each line with `ok` or `error: <reason>`
before the host sends the next, so the host never overruns the chip.

| Command | Meaning |
|---|---|
| `G0` / `G1 X Y Z E F` | Linear move; mm and mm/min, absolute |
| `G28` | Home (endstop axes) |
| `G90` / `G91` | Absolute / relative positioning |
| `G92 X Y Z E` | Set current position |
| `M104 S` / `M109 S` | Hot-end target °C; M109 waits for it |
| `M140 S` / `M190 S` | Bed target °C; M190 waits |
| `M141 S` | Chamber target °C |
| `M84` | Disable drivers |
| `M112` | Emergency stop: abort all motion, all heaters off |
| `M24` | Resume a print paused by the layer inspection (section 5) |
| `M114` | Report position |
| `M105` | Report temperatures |

Anything else is answered `error: unsupported`. Layer changes are taken from
`;LAYER:n` comments, which trigger the once-per-layer inspection of the layer
that just ended; `;END` or `;LAYER:END` marks the end of the last layer, so
it is inspected too. The firmware that implements this is `sw/c/printer`
(section 4.1).

### 4.1 Firmware

`sw/c/printer` implements sections 4–6. It runs as one cooperative loop: every
wait (for a move, a temperature, a camera frame, the next line) calls the
control loops, which kick the heater watchdog, and kicks the system watchdog.
Nothing runs from an interrupt, so a stuck loop stops the kicks (section 5).

| Module | Does |
|---|---|
| `gcode.c` | Parses one line into a command; host-tested (`test/gcode_test.c`) |
| `planner.c` | Millimetres to motor steps through CoreXY; soft limits; feed and step-rate limits; homing (fast, back off 2 mm, slow); park and unpark. One move at a time on a trapezoidal speed profile (1000 mm/s² in X and Y, 200 in Z, from 10 mm/s), fed to the motion queues in 2 ms slices with every axis in step; no look-ahead yet, so every move starts and ends slow |
| `thermal.c` | Thermocouples at 4 Hz, thermistors at 1 Hz, PI with anti-windup, the firmware checks of section 5, T and E records. A lower set point is approached on a ramp (`DOWN_*_CS`) with the integral held, so the temperature does not dip below it; `util/run_printer_step.sh` checks this against the printer model |
| `layer.c` | The layer change: lift and park clear of the camera, capture with the LED ring, classical check against the path from the G-code, decide, L record, return |
| `fdir.c` | Fault reactions and F records: a safety fault turns every heater off, aborts motion and halts; a print fault pauses with the head parked |
| `telemetry.c` | Record formatting and time since reset |

Layer decision: good continues; under- and over-extrusion change the flow by
10 % for the next layer (70–130 %); a layer shift re-homes X and Y; stringing
has no correction and continues. A defect in MAX_RETRIES (3) layers in a row
pauses the print. With the networks built in (`PRINTER_CLASSIFIER`), the
firmware acts only when the classifier and the classical check agree, runs
the networks once more if they do not, and pauses if they still disagree.
Until the networks are trained, the classical check acts alone.

The classical check here is the first part of the one in
[model-architecture.md](model-architecture.md), section 7: it measures how
much of this layer's path is covered with bead, and finds bright material away
from every path printed so far; if that material fits this layer's path
moved by up to 6 mm, it is a layer shift. It also keeps a 1 mm map of how
high the part stands, read from the brightness (a taller stack is lit more):
when under half of this layer's path rose but cells beside it did, the layer
was laid on a shifted one and is a layer shift too, even if it lines up with
the layer below. Warping and the line-texture
measures are not done yet.

## 5. Safety envelope

Each protection is enforced by the lowest layer that can enforce it, so a
software fault cannot remove it.

| Hazard | Hardware (no software involved) | Firmware |
|---|---|---|
| Heater over-temperature | Bimetallic cutout in series with the heater supply; emergency stop | Cut the heater above the maximum temperature (2.2); thermal-runaway check: temperature not rising while heating, falling while holding, or more than 15 °C above the set point (after a set point is lowered, above the lowest temperature reached on the way down) |
| Heater stuck on after a crash | Heater watchdog (`0x1001_1000`): heater channels are on only while it is armed and kicked; it cannot be disabled once enabled, and a wrong kick value trips it | Kick from the control loop, not from an interrupt, so a stuck loop stops the kicks; timeout 1 s |
| Bed or chamber over-temperature, open or shorted thermistor | Thermal interlock (`0x1001_4000`): bed and chamber heaters are off while their thermistor reading is outside its window or stale, and every heater while the die is outside −40 to 85 °C; windows locked once armed | Set the windows from the thermistor circuit before arming (checklist S7) |
| Firmware hung or corrupted | System watchdog (`0x1001_5000`): resets the SoC if not kicked for 2 s, on a bad kick, and on an Ibex major alert; the reset turns every heater and motor off | Kick from the main loop; at start-up read CAUSE and report it (`F` record) |
| Axis driven into its end | Endstop stops the channel and empties its queue | Soft limits from the build volume |
| Motion while unsafe | `CTRL.ABORT` stops every channel at once | `M112`, and any heater fault, abort motion |
| Repeated failed recovery | — | Bounded retries per layer, then pause the print (3 retries) |
| Wrong correction from the AI | — | Act only when the classifier and the classical image check agree; otherwise pause |

## 6. Telemetry to the host

One line per record, comma-separated, first field a type tag and the second the
time in milliseconds since reset, so logs from different runs line up.

| Tag | Fields after the time | Rate |
|---|---|---|
| `T` | hot end °C, bed °C, chamber °C, die °C, chamber pressure as the gauge's raw XADC code (0–4095; the host converts it with the gauge's curve, checklist C4) | 1 Hz |
| `P` | A, B, Z, E positions in steps | on each move end |
| `L` | layer number, classifier class, confidence, classical-check verdict, action, then the classical check's coverage (%), stray pixel count and the share of the path that rose (%) | once per layer |
| `F` | fault code, detail | when it happens |
| `E` | the 16 error counters (`0x1001_0000`), then the system watchdog's RESETS and CAUSE | 1 Hz |
| `H` | axis (`X`, `Y` or `Z`), where its endstop triggered on the slow approach in steps and in µm, in the coordinates held before this homing, then 1 if the axis had been homed before (since reset, an abort or `M84`), else 0 | at each homing of each axis |

The `H` value is 0 for an axis that is where the firmware thought it was. On
the next homing, anything else is the steps lost or gained since the last
homing, within the endstop's repeatability. That covers a layer shift, and
the motor vacuum test ([test-plan-motor-vacuum.md](test-plan-motor-vacuum.md)).

Example: `T,123450,215.5,90.0,60.2,41,1840`

## 7. Open items found while drafting

These were real mismatches between the parts list and the chip. Items 1–8
are fixed in the chip or decided; item 9 is open.

1. **SPI is too fast for the thermocouples.** Fixed 20 Nov: SPI DIV register;
   DIV 6 gives 4.17 MHz, within the MAX6675's 4.3 MHz.
2. **ADXL345 on SPI needs mode 3 and at most 5 MHz.** Decided 20 Nov: it
   runs on I²C (it supports both), at address 0x53.
3. **Heater PWM is far too fast.** Fixed 20 Nov: a 16-bit prescaler per PWM
   channel, down to about 3 Hz (10 Hz with prescale 19530 and max 255).
4. **No chip selects.** Fixed 20 Nov: four CS outputs in the SPI block (CS
   register). CS0 and CS1 are pinned (section 8); CS2 and CS3 are not needed.
5. **XADC aux inputs.** The XADC block reads any aux channels chosen at build
   time (`AuxMask`); section 8 assigns five. Aux inputs take 0–1 V only, so
   sensor circuits must be scaled to 1 V. The board's potentiometer is on
   VP/VN, which is useful for testing. Owner: Printer (circuits).
6. **Pin budget.** Planned in section 8: every signal has a pin, with one
   spare. This moves SPI, I²C and motion off the pins tested so far, because
   only those pins can take analogue inputs. Owner: Lead, with Printer and
   Chip.
7. **Chamber pressure.** Decided 20 Nov: the dial gauge in the parts list
   stays, read by hand at the start and end of each print, since the pump is
   off while printing and the pressure changes slowly. AIN2 (VAUX2) is kept
   free for a gauge with an electrical output if one is added. Changed
   29 Dec: an electrical gauge is added on VAUX2 and logged in the T record,
   because the pressure sweep now goes down to 10⁻³ mbar (printer
   requirements PR-VAC-05, PR-VAC-06). VAUX2 is already in the XADC's
   `AuxMask`, so the chip needs no change.
8. **I²C hang on a stuck bus.** Fixed 20 Nov: hardware TIMEOUT (25 ms by
   default); the controller releases the bus and reports it.
9. **Camera resolution.** Open, 23 Dec: a whole-bed view at 320×240 is too
   coarse for the inspection (section 3.1). Proposed: windowed capture from
   the full sensor, which sets the camera's mount, lens and field of view.
   Owner: Printer (mount, optics, checklist V1–V5), Chip (sensor windowing
   on a real camera).


## 8. Pin plan

**Status:** in `data/pins_boolean.xdc` since 20 Nov; the camera since
21 Nov. Pins are
from the board schematic (Real Digital, Boolean V2I1, sheets 5, 6, 11, 12).
Header pin numbers are those of the 2×15 connectors: 1–4 and 10–13 on one
row, 18–21 and 27–30 on the other, 7–9 and 22–24 the GPIO pins between them.

**Why things move.** XADC aux inputs exist only on bank 15, which is J1
(PMODA, PMODB). Today SPI, I²C and motion use every analogue-capable pin
there. The plan gives J1's analogue pairs to the sensors that need them and
moves the digital signals to J2 (PMODC, PMODD) and the J1 pins that cannot be
analogue.

**Connectors available:** J1 22 signals, J2 22 signals, four servo headers
(J4–J7: signal through 510 Ω, GND, VS). Audio and the on-board QSPI flash pins
are not available. Needed: 47 signals. Spare: 1.

### J1: analogue inputs, buses, load cell, endstops

| Signal | Net | FPGA pin | Header pin | Notes |
|---|---|---|---|---|
| Bed NTC (VAUX0 P/N) | JA1_P/N | B13/A13 | 1/2 | Unipolar; N to the sensor ground |
| Chamber NTC (VAUX8 P/N) | JA2_P/N | B14/A14 | 3/4 | |
| MQ-135 (VAUX9 P/N) | JA3_P/N | E12/D12 | 30/29 | Divide its 0–5 V output to 1 V |
| Piezo (VAUX1 P/N) | JB1_P/N | B15/A15 | 10/11 | Biased to 0.5 V |
| Chamber pressure (VAUX2 P/N) | JB2_P/N | B17/A17 | 12/13 | Pressure gauge output, divided to 1 V (item 7) |
| I²C SCL / SDA | JA4_P/N | C13/C14 | 28/27 | Camera SCCB shares this bus |
| HX711 SCK / DOUT | JB3_P/N | B16/A16 | 21/20 | |
| Endstop X / Y | JB4_P/N | C17/B18 | 19/18 | Pull-up; analogue-capable (VAUX10) if needed |
| SPI SCK, MOSI, MISO | JAB_0, 1, 2 | C18, E18, G18 | 7, 8, 9 | MOSI only for the loopback test |
| SPI CS0, CS1 (MAX6675 ×2) | JAB_3, 4 | H18, F18 | 22, 23 | |
| Endstop Z | JAB_5 | D18 | 24 | |

`AuxMask` becomes `16'h0307` (VAUX0, 1, 2, 8, 9).

### J2: camera and motion

| Signal | Net | FPGA pin | Header pin |
|---|---|---|---|
| Camera D0–D3 | JC1_P/N, JC2_P/N | T6, T5, R5, T4 | 1–4 |
| Camera D4–D7 | JC3_P/N, JC4_P/N | R7, R6, P6, P5 | 30–27 |
| Camera PCLK, HREF, VSYNC | JCD_0, 1, 2 | M5, L6, K6 | 7, 8, 9 |
| Camera XCLK | JCD_3 | J6 | 22 |
| Driver enable (all, active low) | JCD_4 | K3 | 23 |
| Spare | JCD_5 | M3 | 24 |
| STEP/DIR A | JD1_P/N | R4/T3 | 10/11 |
| STEP/DIR B | JD2_P/N | N5/N4 | 12/13 |
| STEP/DIR Z | JD3_P/N | L5/M4 | 21/20 |
| STEP/DIR E | JD4_P/N | K4/L4 | 19/18 |

The camera's data and power share PMODC. Its RESET and PWDN are tied on the
camera board, and its SCCB goes on the I²C bus (address 0x21, no clash). XCLK
is driven at 12.5 MHz and the camera is sampled with the 50 MHz system clock,
so no clock-capable pin is needed. All of motion sits on PMODD, so the
driver board takes one Pmod cable.

### Servo headers: heaters and LED ring

| Output | Header | FPGA pin | PWM channel |
|---|---|---|---|
| Hot end | J4 (SERVO0) | M14 | 12 |
| Bed | J5 (SERVO1) | M16 | 13 |
| Chamber walls | J6 (SERVO2) | L15 | 14 |
| Camera LED ring | J7 (SERVO3) | L16 | 15 |

Each header has its own ground and a 510 Ω series resistor, which suits an
opto-isolator input (about 3 mA). Leave VS unconnected. Channels 12–15 sit
above the 12 that the demo programs sweep, so a demo cannot switch a heater
on. The watchdog (WP2) will drive all four low.

The HX711 is read by firmware through GPIO (SCK is output bit 16, DOUT input
bit 19). Endstops X, Y and Z feed motion channels 0, 1 and 2. On CoreXY an X
or Y move turns both motors, so the firmware sets the motion block's CoreXY
mode, in which the X and Y endstops stop both motors; the hardware stop
applies as is to Z. (Before 26 Dec 2026 the block stopped only the endstop's
own channel, and the firmware had to home X and Y by polling.)

## 9. Change log

| Date | Change |
|---|---|
| 20 Nov 2026 | First draft from the chip as built and the proposal's parts list. |
| 20 Nov 2026 | Items 1, 3, 4 and 8 fixed in the chip; item 5 partly. |
| 20 Nov 2026 | Pin plan (section 8) applied to the board pin file; items 5 and 6 closed. |
| 20 Nov 2026 | Target values chosen for mechanics, heaters and sensor limits; items 2 and 7 decided; heater watchdog added. |
| 21 Nov 2026 | Camera pins added to the board pin file; the camera block and the QSPI weight streamer built. |
| 21 Nov 2026 | Thermal interlock, system watchdog and error counters added to the safety envelope. Values to confirm on the machine listed in [printer-checklist.md](printer-checklist.md). |
| 23 Dec 2026 | Section 3.1: camera resolution and windowed capture, with target values for the camera's mount, view, focus and lighting; open item 9. |
| 26 Dec 2026 | Section 2.1 and 8: the motion block's CoreXY mode stops both motors on the X and Y endstops; the firmware no longer homes X and Y by polling. |
| 28 Dec 2026 | Section 4: `M24` (resume) and the `;END` marker; section 4.1, the printer firmware; section 6: the L record's two classical-check fields, and the E record carries all 15 error counters. Motion: the CoreXY endstop compare made signed (homing that triggered at coordinate 0 ran through the endstop). Later the same day: section 4.1, acceleration in the planner and the height map in the layer check; section 6, the L record's third field. |
| 29 Dec 2026 | Section 2.1: Z 10 mm/s and 200 mm/s², E 30 mm/s, the values the firmware uses (were 5 mm/s, 100 mm/s² and 25 mm/s). The values are now kept in `data/printer_params.json`; the printer's requirements are in [printer-requirements.md](printer-requirements.md). |
| 29 Dec 2026 | Section 3 and item 7: an electrical pressure gauge on VAUX2; section 6: the T record carries its raw code. Section 4.1: a lower set point is reached on a ramp, without a dip; section 5: the runaway check after a set point is lowered (before, lowering the hot end by more than 15 °C was taken for a runaway). |
| 30 Dec 2026 | Section 6: the E record carries 16 error counters; the new one counts disagreements of the voted peripheral state registers (C2 and C3). |
| 31 Dec 2026 | Section 6: the H record, where each endstop triggered at homing, for the motor vacuum test and for measuring layer shifts. |

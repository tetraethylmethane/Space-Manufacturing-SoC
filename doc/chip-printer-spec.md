# Chip-to-printer interface specification

**Status:** draft for the month-2 gate (30 Nov 2026). Owner: Lead and
integration. Reviewers: Chip, Firmware, Printer.
**Fills in:** values marked **TBD (Printer)** or **TBD (Firmware)** are for
that team to supply; everything else is what the chip already does.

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
| 0 | CoreXY motor A | PMODB 1 (B15) | PMODB 2 (A15) | |
| 1 | CoreXY motor B | PMODB 3 (B17) | PMODB 4 (A17) | |
| 2 | Z | PMODB 1, other row (B16) | PMODB 2, other row (A16) | |
| 3 | Extruder (E) | PMODB 3, other row (C17) | PMODB 4, other row (B18) | Bowden, motor outside the chamber |

The frame is CoreXY, so channels 0 and 1 are motors, not X and Y. Firmware
converts: A = X + Y, B = X − Y.

What the hardware guarantees:

- STEP high for 2.5 µs; at least 5 µs between steps (200 k steps/s per
  channel). TMC2209 needs 100 ns, so this has a wide margin.
- DIR changes only while STEP is low, and at least 2.5 µs before the next
  step.
- Moves are queued as segments (count, first interval, interval change per
  step), so speed and linear acceleration are exact to the 20 ns clock.
  Channels queued together start on the same clock.
- An endstop stops its channel in hardware and empties its queue, without
  firmware. Moving away from a triggered endstop is allowed.

To be supplied:

| Item | Value |
|---|---|
| Steps per mm, A/B and Z | TBD (Printer) |
| Steps per mm of filament, E | TBD (Printer) |
| Microstepping and how it is set (MS pins or TMC2209 UART) | TBD (Printer) |
| Maximum speed and acceleration, XY / Z / E | TBD (Printer) |
| Build volume and soft limits | TBD (Printer) |
| Endstops: which axes, switch type, polarity | TBD (Printer); X and Y min proposed |
| Driver enable: one shared pin or one per channel; TMC2209 EN is active low | TBD (Printer) |

### 2.2 Heaters

Hardware: `pwm` block at `0x1000_5000`. Each heater is switched by a MOSFET or
solid-state relay behind an opto-isolator, in series with the hardware
thermal cutout and emergency stop (section 5).

| Heater | Power | Switch | PWM channel | Pin |
|---|---|---|---|---|
| Hot end | 40 W | MOSFET | TBD | TBD |
| Bed | 40 W hold in vacuum (100 W in air), ~360 W warm-up | SSR | TBD | TBD |
| Chamber walls | 25–80 W | TBD | TBD | TBD |

| Item | Value |
|---|---|
| Maximum temperature, hot end / bed / chamber | TBD (Printer); hot end rated 300 °C |
| Control period and method (PID, bang-bang) | TBD (Firmware) |

### 2.3 Other outputs

| Output | Interface | Pin |
|---|---|---|
| LED ring for the camera | GPIO, on/off | TBD |
| Vacuum pump | **not** controlled by the chip; manual, off while printing | — |

There are no fans: the chamber runs at 1 mbar.

## 3. Sensors (printer to chip)

| Quantity | Part | Interface | Address / select | Rate | Valid range | Fault if |
|---|---|---|---|---|---|---|
| Nozzle temperature | 2 × MAX6675 thermocouple | SPI, read-only | chip select TBD | 4 Hz (conversion ~0.2 s) | 0–1023 °C | open thermocouple bit set; the two disagree by > TBD °C |
| Bed and chamber temperature | NTC thermistors | XADC aux inputs | channel TBD | 10 Hz | TBD | open or short circuit |
| Layer thermal image | MLX90640, 32 × 24 | I²C | 0x33 | once per layer | −40–300 °C | no ACK; frame CRC/status bad |
| Layer image | OV7670, 320 × 240 grey | parallel + SCCB | 0x21 (SCCB) | once per layer | — | frame timeout |
| Filament feed | AS5600 magnetic encoder | I²C | 0x36 | 100 Hz | 12-bit angle | feed differs from commanded E by > TBD % |
| Extrusion force | 1 kg load cell + HX711 | 2-wire (clock, data), GPIO | — | 10 or 80 Hz | TBD | force > TBD (clog) |
| Vibration | ADXL345 | I²C (see 7.2) | 0x53 | TBD | ±16 g | — |
| Acoustic | piezo contact disc | XADC aux input | TBD | TBD | — | — |
| Chamber humidity, gas temperature | BME280 | I²C | 0x76 | 1 Hz | — | — |
| Off-gassing | MQ-135 | XADC aux input | TBD | 1 Hz | — | above TBD |
| Chamber pressure | analogue gauge | read by hand for now | — | — | — | — |
| Controller power | INA226 | I²C | 0x40 | 10 Hz | — | — |
| Die temperature, FPGA supplies | XADC internal | — | — | continuous | 1.0 V / 1.8 V ± 5 % | out of range |

I²C runs at 400 kHz on one bus (PMODA, other row). The addresses above do not
clash. The BME280 cannot read 1 mbar (its range starts at 300 hPa), so chamber
pressure needs its own gauge reading; see 7.5.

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
| `M114` | Report position |
| `M105` | Report temperatures |

Anything else is answered `error: unsupported`. Layer changes are taken from
`;LAYER:n` comments, which trigger the once-per-layer inspection.

## 5. Safety envelope

Each protection is enforced by the lowest layer that can enforce it, so a
software fault cannot remove it.

| Hazard | Hardware (no software involved) | Firmware |
|---|---|---|
| Heater over-temperature | Bimetallic cutout in series with the heater supply; emergency stop | Cut the heater above the maximum temperature (2.2); thermal-runaway check: temperature not rising while heating, or falling while holding |
| Heater stuck on after a crash | Watchdog (WP2) drops all heater outputs | — |
| Axis driven into its end | Endstop stops the channel and empties its queue | Soft limits from the build volume |
| Motion while unsafe | `CTRL.ABORT` stops every channel at once | `M112`, and any heater fault, abort motion |
| Repeated failed recovery | — | Bounded retries per layer, then pause the print (TBD (Firmware): count) |
| Wrong correction from the AI | — | Act only when the classifier and the classical image check agree; otherwise pause |

## 6. Telemetry to the host

One line per record, comma-separated, first field a type tag and the second the
time in milliseconds since reset, so logs from different runs line up.

| Tag | Fields after the time | Rate |
|---|---|---|
| `T` | hot end °C, bed °C, chamber °C, die °C | 1 Hz |
| `P` | A, B, Z, E positions in steps | on each move end |
| `L` | layer number, classifier class, confidence, classical-check verdict, action | once per layer |
| `F` | fault code, detail | when it happens |
| `E` | error-counter values (WP2) | 1 Hz |

Example: `T,123450,215.5,90.0,60.2,41`

## 7. Open items found while drafting

These are real mismatches between the parts list and the chip today. Each needs
an owner and a decision before the printer is wired.

1. **SPI is too fast for the thermocouples.** Fixed 20 Nov: SPI DIV register;
   DIV 6 gives 4.17 MHz, within the MAX6675's 4.3 MHz.
2. **ADXL345 on SPI needs mode 3 and at most 5 MHz.** Proposed: run it on I²C
   instead (it supports both), at address 0x53. Owner: Printer, Chip.
3. **Heater PWM is far too fast.** Fixed 20 Nov: a 16-bit prescaler per PWM
   channel, down to about 3 Hz (10 Hz with prescale 19530 and max 255).
4. **No chip selects.** Fixed 20 Nov: four CS outputs in the SPI block (CS
   register). CS0 is on PMODA pin 4, CS1 on the I²C row pin 3; CS2 and CS3
   need pins (item 6).
5. **XADC aux inputs.** The XADC block now reads any aux channels chosen at
   build time (`AuxMask`). Still open: which channels and pins, from item 6.
   Aux inputs take 0–1 V only, so thermistor dividers must be scaled to 1 V.
   The board's potentiometer is on VP/VN, which is useful for testing.
   Owner: Printer (circuits), Chip (pins).
6. **Pin budget is tight.** PMODA holds SPI and I²C; PMODB holds STEP/DIR. The
   camera needs about 14 signals, which takes most of PMODC and PMODD. Driver
   enables, endstops, chip selects, the HX711 and the LED ring must fit in what
   is left (servo header, spare Pmod pins). Owner: Lead, with Printer and Chip.
7. **Chamber pressure** is not read by the chip. Decide whether the gauge
   stays manual or gets an analogue output on an XADC input. Owner: Printer.
8. **I²C hang on a stuck bus.** Fixed 20 Nov: hardware TIMEOUT (25 ms by
   default); the controller releases the bus and reports it.

## 8. Change log

| Date | Change |
|---|---|
| 20 Nov 2026 | First draft from the chip as built and the proposal's parts list. |
| 20 Nov 2026 | Items 1, 3, 4 and 8 fixed in the chip; item 5 partly. |

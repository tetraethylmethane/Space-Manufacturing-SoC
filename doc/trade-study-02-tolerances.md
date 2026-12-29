# Trade study 02: motion tolerances

**Status:** draft, 29 Dec 2026. Closes open item 2 of
[printer-requirements.md](printer-requirements.md) once the Printer and
Vision teams agree. Owner: Printer. Reviewers: Vision, Firmware.

## 1. The problem

Three requirements give the motion tolerances, and two of them are still TBC:

| Requirement | Now says | Problem |
|---|---|---|
| PR-MOT-02 | Steps per millimetre within 0.5 % over full travel | 0.5 % of 120 mm is 0.6 mm, six times what PR-MOT-07 allows |
| PR-MOT-04 | Homing repeats, TBD, "at least 0.1 mm" | No number, and no method to measure it |
| PR-MOT-07 | The head within 0.1 mm of where the firmware believes it is, over a whole job | No error budget behind it; the other two must fit inside it |

PR-MOT-07 is the one that matters, because the layer-shift check relies on
it: the check must never see a shift that the printer did not make. This
study builds an error budget for PR-MOT-07, then sets PR-MOT-02 and PR-MOT-04
from it.

## 2. What the camera can see

The layer camera gives at least 4 px/mm, so one pixel is 0.25 mm on the part
(`cam_px_mm`, PR-CAM-02). The classical check calls it a layer shift when
material fits this layer's path moved by up to 6 mm (spec section 4.1). A real
shift, from a skipped belt tooth (2 mm) or lost steps, is at least several
pixels.

PR-MOT-07's 0.1 mm is less than half a pixel. So the camera cannot measure
the printer's own error, and does not need to. The 0.1 mm has a different
job: it keeps the printer's normal error well below the smallest shift the
check reports, so a good print is never flagged. With a reporting threshold of
about one pixel, the margin is 0.25 / 0.1 = 2.5. This is why 0.1 mm is kept
rather than relaxed.

## 3. Where the error comes from

Numbers are for X and Y: GT2 belt, 20-tooth pulley (40 mm per turn, pitch
radius 6.37 mm), 1.8° motor, 16 microsteps, 80 steps/mm (`steps_mm_ab`).

**Scale (steps per mm).** The nominal value follows from the pulley and the
belt pitch. The real one differs by the belt's effective pitch line under
tension, and is found by measurement (checklist M1). Any scale error grows
with distance from home, so it is largest at the far side of the bed.

**Step angle.** Common 1.8° motors are specified to ±5 % of a full step, at
full step and no load (RS and other datasheets). That is ±0.09° of shaft
rotation, or ±0.010 mm at the pulley. The error is tied to the rotor's
position within a turn, so it repeats and does not add up over travel.
Microstepping adds resolution but not accuracy (Analog Devices), so the
microstep positions between full steps are less accurate than this. That
error also repeats, and its size is covered by the frame and belt
allowances below.

**Belt stretch under acceleration.** A 1-inch 2M GT2 belt has a measured
modulus of 18,000 lb per unit strain per inch of width (MIT test report).
Scaled to a 6 mm belt, that is EA ≈ 19 kN. This is our extrapolation, and
GT2 stiffness is not linear (Robotics, 2018), so it is an estimate. At the
firmware's 1,000 mm/s² and an assumed 1 kg moving mass, the force on a belt
is about 1 N. That gives a strain of 5 × 10⁻⁵, or about 0.03 mm over a 0.5 m
belt span. It acts only while the head accelerates, so it moves the printed
path, not the head's position at rest.

**Temperature.** The chamber runs at 60 °C (checklist H5), 40 K above the
room. An aluminium bed grows by 23 × 10⁻⁶ /K × 40 K × 120 mm = 0.11 mm across
the bed. The frame grows too. This alone would use the whole PR-MOT-07
budget, unless M1 and the camera grid (V5) are both measured at the working
temperature. After that, only the variation around the working temperature
counts: ±2 °C gives about 0.006 mm.

**Homing.** After homing, the position is wherever the switch tripped on the
slow second approach. The firmware's second approach is at a quarter of
`HOME_FEED_XY`, that is 12.5 mm/s (`planner.c`), and it stops within one
microstep (0.0125 mm). The rest is the switch's own repeatability. Vendors
claim 0.003–0.005 mm for precision switches (Duet3D forum), but there is no
standard method and ordinary switches publish nothing. So it is measured
(section 6).

**Frame and gantry deflection.** PR-STR-01 asks the frame to keep the head
inside PR-MOT-07 under full speed and acceleration. The budget below gives it
an allocation that the Fusion analysis has to meet.

## 4. Options

| | A. Keep the requirements as written | B. Budget from PR-MOT-07 down (recommended) | C. Relax PR-MOT-07 to 0.25 mm |
|---|---|---|---|
| PR-MOT-02 | 0.5 % | 0.05 %, measured at working temperature | 0.15 % |
| PR-MOT-04 | "at least 0.1 mm" | 0.02 mm, 3σ, measured | 0.05 mm |
| PR-MOT-07 | 0.1 mm | 0.1 mm, root sum of squares of the budget | 0.25 mm |
| Consistent? | No: PR-MOT-02 alone breaks PR-MOT-07 | Yes | Yes |
| Layer-shift check | Can false-trip on a good print near the far edge | Margin 2.5 on a one-pixel threshold | No margin: the printer's error equals one pixel |
| Effort | None | One calibration at temperature (M1, V5); a homing test | None |

## 5. Recommendation

Choose **B**. The budget for X and Y, at the far edge of the bed:

| Source | Allocation (mm) | How it is held |
|---|---|---|
| Homing | 0.02 | PR-MOT-04, measured (section 6) |
| Scale, 0.05 % × 120 mm | 0.06 | PR-MOT-02, M1 at working temperature |
| Step angle | 0.01 | Motor datasheet |
| Temperature variation, ±2 °C | 0.01 | Wall and bed control (PR-THM-01) |
| Frame and gantry deflection | 0.03 | PR-STR-01, Fusion analysis |
| Belt stretch under acceleration | 0.03 | Belt tension, mass from the CAD |
| **Root sum of squares** | **0.08** | Inside PR-MOT-07's 0.1 mm |
| Straight sum, for reference | 0.16 | |

The root sum of squares is fair here because the sources are independent and
each is verified on its own. It is not fair for one source that has not been
measured, so every line keeps its own pass mark.

**Z.** The Z screw has an 8 mm lead, so a full step is 0.04 mm and the step
angle error is 0.002 mm. What matters for Z is layer height: an error of a
few hundredths of a millimetre on a 0.2 mm layer changes the squash and the
bond. Proposed: each layer within 0.02 mm, and 0.1 mm over the full 100 mm,
both measured with a dial indicator. The screw's own lead error is not known
until the part is chosen, so these are TBC. Backlash in the Z nut changes
sign when the printer is inverted (trade study 07), so Z is measured in every
orientation.

**E.** E is not a position. The filament encoder measures the feed
independently (PR-EXT-03), so the extruder's steps per mm only has to be close
enough for the flow check: within 1 % (TBC with the Firmware team).

## 6. Tests

- **Homing (PR-MOT-04).** Mount a dial indicator with 0.001 mm resolution on
  the frame, touching the carriage. Home 30 times from random positions,
  at working temperature. Pass if 3σ of the readings is under 0.02 mm. If it
  fails, slow the second approach first (it is a single constant), then change
  the switch.
- **Scale (PR-MOT-02).** Checklist M1 as written, but with the chamber at
  working temperature, and over the full 120 mm, not 100 mm. Pass if the error
  after correction is under 0.05 %, that is 0.06 mm.
- **Whole budget (PR-MOT-07).** Print the acceptance job and measure a
  reference mark at the start and end against the bed grid. This is the test
  that PR-MOT-07 names; the two above make sure it can pass.

## 7. Document changes

- PR-MOT-02: "within 0.05 % over full travel, measured at working temperature".
  For E: "within 1 %".
- PR-MOT-04: "Repeatability 0.02 mm, 3σ, over 30 homings at working
  temperature".
- PR-MOT-07: the tolerance stays at 0.1 mm, TBC removed; the rationale points
  to this study's budget.
- New, for Z: "Each layer within 0.02 mm of its commanded height; 0.1 mm over
  the full height; in every orientation of PR-ENV-03" (TBC until the screw is
  chosen).
- Checklist M1 and V5: done at working temperature.
- PR-STR-01: its share is 0.03 mm.

## 8. Sources

- Step angle accuracy: RS Pro hybrid stepper datasheet,
  <https://confluence.slac.stanford.edu/download/attachments/456196196/StepperMotorRS535-0489.pdf?api=v2>
- Microstepping and accuracy: Analog Devices, "Mastering Precision:
  Understanding Microstepping in Motion Control",
  <https://www.analog.com/en/resources/analog-dialogue/articles/mastering-precision-understanding-microstepping.html>
- GT2 belt modulus: MIT belt tensile properties report,
  `BeltTensileProperties.pdf` (MIT course material)
- Homing switch repeatability claims: Duet3D forum,
  <https://forum.duet3d.com/post/142279>
- Homing with mechanical endstops on the TMC2209: Analog Devices EngineerZone,
  <https://ez.analog.com/motor-control-hardware-platforms2/f/q-a/603155/tmc2209-homing-accuracy-with-mechanical-end-stops-only-not-stall-detection>

## 9. Change log

| Date | Change |
|---|---|
| 29 Dec 2026 | Draft. |

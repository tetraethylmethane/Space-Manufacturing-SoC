# Trade study 07: orientations for testing

**Status:** draft, 29 Dec 2026. Closes open item 7 of
[printer-requirements.md](printer-requirements.md) once the Lead decides.
Owner: Lead. Reviewers: Printer, Firmware, Chip.

## 1. The problem

Gravity cannot be removed on the ground. The paper's answer is to remove
convection with the chamber, and to test the body force on the melt by
printing in several orientations: "specimens are printed upright, on their
side and inverted, and results that do not depend on the direction of
gravity are unlikely to depend on its presence."

The requirements say less than the paper. PR-ENV-03 asks for "upright and on
its side", with the orientations TBD, and PR-STR-04 and PR-EXT-02 depend on
it. This study chooses the orientations, and finds what each one does to the
machine.

## 2. What the literature says

- **Print angle to gravity changes strength.** A study in Acta Astronautica
  printed FDM specimens at 0° to 90° to gravity, in 15° steps, treating one
  end of the range as a stand-in for microgravity. Tensile strength and
  fracture strain fell as the print angle increased, while compression
  improved from 0° to 15°. A York University thesis reports the same
  experiment. We have read the abstracts and a summary, not yet the full
  paper; its authors and DOI are to be confirmed before the paper cites it.
- **Flight results.** NASA's 3D Printing in Zero-G mission compared parts
  printed on the ISS with ground controls and found no engineering-significant
  effect of microgravity on the process (Prater et al., 2019, already cited in
  the paper).

Taken together: the effect of gravity's direction is small but measurable,
which is what an orientation test can show. The testbed's job is to show that
its *results*, such as bond strength and the inspection's decisions, do not
change with orientation.

## 3. The orientations

The printer's axes are those of the CAD: Z up, the gantry (X beam and
carriage) moving along Y, the carriage alone along X.

| | Gravity along | What moves against gravity | Why test it |
|---|---|---|---|
| O1, upright | −Z | The bed, on the Z screw | The reference |
| O2, on its side | −Y | The whole gantry, on the belts | The heavier moving mass across the belts; the bead deposited sideways |
| O3, inverted | +Z | The bed, the other way | The bead pulled away from the part; the most different from O1 |
| O4, on its other side | −X | The carriage alone | As O2 with less mass; adds little |

## 4. What each orientation does to the machine

**The Z screw does not hold the bed.** The screw has an 8 mm lead. With a
mean diameter of about 7 mm its lead angle is atan(8 / (π × 7)) ≈ 20°. A
screw holds its load only when the friction coefficient exceeds about the
tangent of the lead angle, here about 0.36 (power-screw mechanics, Penn State
Mechanics Map), and vibration can break even that. Brass and plastic nuts on
steel run well below 0.36. So whenever the Z driver is disabled, the bed moves
under gravity:

- in O1 it drops, away from the nozzle: harmless;
- in **O3 it falls towards the nozzle**, and the part hits a nozzle that may
  still be hot.

**The belts do not hold the gantry.** In O2 a disabled A and B lets the
gantry slide to the low end of its travel. From the middle of the bed that is
60 mm. At free fall the gantry would arrive at about 1.1 m/s, less what
friction and the motors' detent take. The nozzle drags through the part on
the way.

**When the drivers are disabled.** In the firmware, on M84, at the end of a
job, and when the fault handler halts the printer (`planner_disable`,
`fdir.h`). Also at every reset of the chip: the fault-injection campaigns
reset it on purpose many times. What the TMC2209 enable lines do while the
FPGA reconfigures depends on their pull resistors, and is to be checked
(TBC, Chip).

**Other effects.**

- **Backlash in Z** changes sign between O1 and O3, since the bed's weight
  loads the nut from the other side. Trade study 02 measures Z in every
  orientation. A spring-loaded anti-backlash nut keeps it the same.
- **Debris.** Purged filament and stray strands fall towards the lid in O3,
  that is, onto the camera window (trade study 04). Purging goes into a
  closed bin, and the window is checked after each O3 print.
- **Filament path.** PR-EXT-02 already asks that its tension not rely on
  gravity. It is tested in O1–O3.
- **Cooling loop.** It is pumped (trade study 03), so it works in every
  orientation. This is one reason trade study 03 did not choose a heat pipe.
- **Handling.** About 23 kg with its hoses (trade study 06). Turning it needs
  a fixture that holds it in each orientation without disconnecting the pump
  hose, the coolant tubes or the cables.

## 5. Options

| | A. O1 and O2, as PR-ENV-03 says now | B. O1, O2 and O3, as the paper says (recommended) | C. All four |
|---|---|---|---|
| Matches the paper | No | Yes | Yes, more |
| Covers gravity reversed | No | Yes | Yes |
| Machine changes | Hold for the gantry in O2 | As A, plus a bed that cannot fall in O3 | As B |
| Specimen sets, each at three pressures (PR-ACC-02) | 2 × 3 = 6 | 3 × 3 = 9 | 4 × 3 = 12 |
| Time | Least | One more set of prints | Two more |

## 6. Recommendation

Choose **B**: upright, on its side with gravity along −Y, and inverted. It is
what the paper claims, it includes the case where gravity is reversed, and
O4 adds little that O2 does not cover.

**Machine changes needed for O2 and O3.** Two ways to stop axes falling:

1. **Keep the drivers holding.** The fault handler stops motion but leaves
   the motors energized at their hold current, and only M84 disables them.
   This needs no hardware. It does not cover a chip reset, which is exactly
   what the campaigns cause. It changes the fault handler's documented
   behaviour (spec section 5), so it is the Firmware and Chip teams' call.
2. **Hold mechanically.** For Z, a screw with a 2 mm lead has a lead angle of
   about 5°, so it holds the bed with a friction coefficient above about
   0.1, which most nut materials give; vibration can still break that. It needs 1,600 steps per
   mm, or 16,000 steps/s at the 10 mm/s Z limit; whether the motion block
   supports that rate is to be checked (Chip). For the gantry in O2, a
   constant-force spring sized to its weight, fitted only for O2.

Proposed: **both**. The firmware change covers halts; the 2 mm Z screw and
the gantry spring cover resets. Until both are in, the fault-injection
campaigns are run in O1 only, and O2 and O3 are used for the specimen
comparison alone.

## 7. Tests

In each of O1, O2 and O3, at working pressure:

1. Home and check the endstops (checklist M8) and the homing repeatability
   (trade study 02).
2. Measure Z layer height and backlash with a dial indicator.
3. Halt the printer from the host and confirm that no axis moves; then
   reset the chip and confirm the same (after the changes above).
4. Print the specimen set of PR-ACC-02, at each pressure of the sweep, from
   the same filament lot and recorded settings.
5. Print the acceptance job, and compare the inspection's decisions with
   those in O1.

## 8. Document changes

- PR-ENV-03: "The printer shall print upright, on its side with gravity
  along −Y, and inverted."
- PR-STR-04 and PR-EXT-02: in every orientation of PR-ENV-03, as now.
- New: "No axis shall move under gravity when the printer halts or the chip
  resets, in any orientation of PR-ENV-03."
- Spec section 5 (fault handler): motion drivers stay at hold current on a
  halt, if the Firmware and Chip teams accept option 1.
- `steps_mm_z` and the Z screw, if the 2 mm lead is chosen: 1,600 steps/mm,
  with checklist M2 and the printer model updated.
- PR-ACC-02: the specimen sets in each orientation.

## 9. Sources

- Print angle to gravity: "An experimental investigation of microgravity
  conditions on FDM-based in-space polymer additive manufacturing", Acta
  Astronautica, <https://www.sciencedirect.com/science/article/pii/S0094576524008014>
  (authors and DOI to be confirmed)
- The same experiment: York University thesis, "Experimental Investigation of
  Effect of Gravity on Properties of Parts",
  <https://yorkspace.library.yorku.ca/server/api/core/bitstreams/518a34ab-c980-41f7-97a2-68448761d4f7/content>
- 3D Printing in Zero-G: Prater et al., 2019 (in `references.bib` of the
  paper as `prater2019zerog`)
- Self-locking screws: Penn State Mechanics Map, power screws,
  <https://mechanicsmap.psu.edu/websites/7_friction/7-4_screws/screws.html>

## 10. Change log

| Date | Change |
|---|---|
| 29 Dec 2026 | Draft. |

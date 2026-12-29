# Trade study 03: the hot end's heat path

**Status:** draft, 29 Dec 2026. Closes open item 3 of
[printer-requirements.md](printer-requirements.md) once the Printer team
decides. Owner: Printer. Reviewers: Lead, Firmware.

## 1. The problem

On Earth a fan on the carriage cools the heat break's cold side. The printer
has no fans (PR-ARC-04), and at working pressure there is no air to move.
PR-THM-04 asks for the heat to be conducted off the moving carriage by one of
the paper's three options: a braided strap, a heat pipe or a fluid loop.
PR-THM-07 adds that the cold side must stay below the filament's glass
transition temperature through a whole print.

## 2. What the path has to carry

**Where the heat must go.** The chamber walls run at 60 °C (checklist H5).
PLA's glass transition is around 55–60 °C. So the cold side has to be held
*below the wall temperature*, and the wall cannot be the heat sink. This
decides more than any other number here: a strap or heat pipe that ends on
the wall cannot meet PR-THM-07 for PLA. Whatever path is chosen has to end on
a sink colder than the wall, and that sink has to be outside the chamber or
fed from outside it.

**How much heat.** Most of the heat flows through the heat break's thin
throat. For a stainless throat of about 2 mm bore, 3 mm outside and 2.5 mm
long (assumed; measure the part chosen), with k = 16 W/m·K and 240 °C to
45 °C across it:

Q = k·A·ΔT / L = 16 × 3.9 mm² × 195 K / 2.5 mm ≈ 5 W.

Heat radiated from the heater block to the cold side adds a little. So the
path is sized for **5 W**, with a 45 °C cold-side target for PLA (the margin
under the glass transition is TBD per material, checklist H10).

**Conductance needed.** From a sink at 20 °C to a cold side at 45 °C, 5 W
needs a total conductance of at least 5 W / 25 K = 0.2 W/K, including every
joint.

**Motion.** The carriage moves 120 mm in X and Y at up to 1,000 mm/s². Any
connection to it adds a force that changes with position, and that force
becomes position error (trade study 02 gives the frame and belt 0.06 mm
together).

**Orientation.** The printer is also tested on its side and inverted (PR-ENV-03,
trade study 07), so the path must work whatever the direction of gravity.

## 3. What published vacuum printers did

Both vacuum FFF printers we reviewed used liquid cooling:

- Kühn-Kauffeldt et al. (Scientific Reports, 2025) printed PLA at about
  10⁻⁴ mbar with a water-cooled extruder and hot end. They ran over 4 h
  without an extrusion failure in vacuum, where in air the same setup failed
  after 2–3 h.
- The same group's PEEK printer (Progress in Additive Manufacturing, 2024)
  used a stainless heat break with a custom water-cooled aluminium cold end.

Both also cooled their motors on the same kind of loop. Spicer et al. (JSR,
2024), cited by the first paper, reached 10⁻⁵ mbar with a passively cooled
hot end. We found no published vacuum printer that cooled its hot end with a
strap or a heat pipe.

## 4. Options

| | A. Copper strap to a cold plate | B. Heat pipe with a flexible section | C. Fluid loop to a chiller outside |
|---|---|---|---|
| Can reach a sink colder than the wall | Only through a cold finger in the wall, fed from outside | As A | Yes: the coolant comes from outside |
| Size for 0.2 W/K over 0.3 m | Copper, k = 390 W/m·K: A = G·L/k ≈ 150 mm² (about 15 × 10 mm solid); about 0.4 kg, much of it moving | Small | Two 4 mm tubes |
| Force on the carriage | Large and position-dependent: a 150 mm² braid is stiff | Small if the flexible section is short, but wicks degrade when flexed | Tube drag, small and roughly constant |
| Works in every orientation | Yes | No: on the ground a wicked heat pipe works worse when the hot end is above the cold end | Yes: the pump drives it |
| Main risk | Fatigue of the braid | Dry-out, fatigue | A leak inside the chamber |
| Published precedent in vacuum FFF | None found | None found | Both papers in section 3 |
| Can also cool the motors (trade study 01) | No | No | Yes, on the same loop |

Pyrolytic graphite straps carry up to about eight times more heat per unit
mass than copper foil (Space Dynamics Laboratory). That makes option A lighter
but no less stiff. It does not change the sink problem.

## 5. Recommendation

Choose **C**, a fluid loop.

- It is the only option that reaches a sink below 60 °C without a cold
  finger, and the only one with a published record in vacuum FFF.
- It works in every orientation, so the orientation tests compare printing,
  not the cooling.
- The same loop can cool the motors if they move inside (trade study 01,
  revised), so there is one loop and one pair of wall crossings.
- The drag is small and does not change much with position. That is easier
  for trade study 02's budget than a stiff strap.

**The risk is a leak.** At 1 mbar, water boils at about −20 °C, so a leak
inside the chamber turns to vapour at once. It raises the pressure, which the
gauge sees (PR-VAC-05), and it can condense on the camera window. Mitigation:

- no fittings inside the chamber except at the cold block and the wall
  feedthrough; all tubing continuous between them;
- a helium or pressure-decay leak check of the loop before each campaign;
- a pressure rise during a print stops the print (a new check in spec
  section 5, from the gauge already planned).

A low-vapour-pressure coolant (a perfluoropolyether, for example) would make
a leak less harmful. It costs more and carries less heat than water, so
water stays the baseline.

**Paper's table.** The paper's Table "Options for Removing Heat From the
Moving Hot End" already lists the fluid loop as the highest conductance and
the highest risk. The sink problem in section 2 should be added: a strap or
heat pipe to the wall cannot hold the cold side below a 60 °C wall.

## 6. Test to decide

On a one-axis rig, at 10⁻³ mbar, with the wall at 60 °C:

1. Fit the hot end with its water-cooled cold block and the planned tubing,
   routed as on the machine.
2. Hold the hot end at 240 °C for 4 h while the axis runs a print-like move
   pattern.
3. Record the cold-side temperature with a thermocouple (checklist H10), the
   coolant inlet and outlet temperatures, and the chamber pressure.
4. Measure the tubing's drag force along the travel with a force gauge, and
   the position error it causes with the dial indicator of trade study 02.

- **Pass:** the cold side stays at or below 45 °C; no pressure rise from the
  loop; the drag uses no more than half of the 0.03 mm allocated to the belt
  and frame together.
- **Fail on drag:** reroute the tubing along a fixed rail with a short
  service loop at the carriage, and retest.
- **Fail on temperature:** lower the coolant temperature or enlarge the cold
  block contact; option A to a cold finger is the fallback.

## 7. Document changes

- PR-THM-04: "The hot end's heat shall be carried off the moving carriage by a
  pumped fluid loop to a sink outside the chamber."
- PR-VAC-02: the loop's two crossings are counted with the feedthroughs.
- A new check in spec section 5: a pressure rise during a print stops it.
- The paper's heat-path table: add that the sink must be colder than the
  wall, and that the choice is the fluid loop.
- PR-THM-07's rationale: "the risk when the cold side is not actively cooled"
  (a water-cooled cold end ran 4 h in vacuum without failure), in place of
  "the failure most reported".

## 8. Sources

- Kühn-Kauffeldt et al., Scientific Reports, 2025, vacuum FFF of PLA,
  <https://pmc.ncbi.nlm.nih.gov/articles/PMC12304254/>
- Kühn-Kauffeldt et al., Progress in Additive Manufacturing, 2024, PEEK
  printed at low pressure, <https://pmc.ncbi.nlm.nih.gov/articles/PMC12267327/>
- Thermal straps, conductance range and graphite against copper: Space
  Dynamics Laboratory, <https://www.sdl.usu.edu/downloads/brochures/thermal-straps.pdf>
- Thermal straps, design: NASA, State of the Art of Small Spacecraft
  Technology, thermal chapter,
  <https://ntrs.nasa.gov/api/citations/20240006644/downloads/STCH_Thermal%20Straps_Submitted_Q2%202024.pdf>
- Heat creep in an air-cooled hot end: E3D V6 documentation,
  <https://e3d-online.com/pages/v6-hotend>

## 9. Change log

| Date | Change |
|---|---|
| 29 Dec 2026 | Draft. |

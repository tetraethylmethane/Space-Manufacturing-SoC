# Trade study 01: the motors and the chamber wall

**Status:** draft, 29 Dec 2026. Closes open item 8 of
[printer-requirements.md](printer-requirements.md) once the Printer team
decides. Owner: Printer. Reviewers: Lead, Chip, Firmware.

## 1. The problem

PR-ARC-03 puts every motor outside the chamber, because steppers lose their
convective cooling in vacuum. PR-VAC-03 lets only belts and the Bowden tube
cross the wall. The paper says the same: CoreXY keeps the motion motors on the
frame "so that only belts cross the boundary".

A belt cannot cross a sealed wall. It is a loop, so it would need a slot in
both directions. With the motors outside, something rotating has to cross the
wall for A, B and Z, and something sliding for the filament. The CAD skeleton
shows this: the A and B shafts pass through the lid, and the Z screw through
the floor.

So the choice is between sealing a moving part where it crosses the wall, and
moving the motors inside.

## 2. What the wall has to do

**Leak budget.** PR-VAC-01 asks the chamber to hold its working pressure
through a print with the pump off, but gives no tolerance. Taking a 4 h print
and the skeleton's inside volume, about 29 L (300 × 300 × 320 mm, less what is
inside):

| Allowed rise | Total leak and outgassing budget |
|---|---|
| 1 → 2 mbar | 29 L × 1 mbar / 14,400 s ≈ 2 × 10⁻³ mbar·L/s |
| 1 → 10 mbar (the paper's convection limit) | ≈ 2 × 10⁻² mbar·L/s |

Every dynamic seal, the filament crossing, the static seals and the
outgassing of everything inside share this budget. The 4 h and the allowed
rise are assumptions; PR-VAC-01 should state them (section 6).

**Position.** PR-MOT-07 allows 0.1 mm. On the A and B pulleys (GT2, 20
teeth, 40 mm per turn) that is 0.9° of shaft rotation, half a full step. On
the Z screw (8 mm lead) it is 4.5°. Anything between motor and pulley that
twists under load, such as a magnetic coupling, has to twist much less than
that.

**Torque.** The loads are small. The torque on an A or B pulley is
T = (m·a + F_friction)·r, with r = 6.37 mm. At the firmware's 1,000 mm/s² and a
moving mass of 1 kg (assumed until the CAD carries masses), m·a·r is
6.4 mN·m. Friction will dominate, and both are far below what a NEMA 17
gives. This matters for every option: the motors can run well below their
rated current.

## 3. Options

| | A. Magnetic rotary feedthrough | B. Shaft seal | C. Motors inside, cooled by conduction | D. Vacuum-rated motors inside |
|---|---|---|---|---|
| What crosses the wall | Nothing moving: torque passes through a closed cup | A turning shaft, through a greased lip or double O-ring seal | Only wires | Only wires |
| Leak | None from the coupling | Measurable; must fit the budget above, and grows with wear | None from motion | None from motion |
| Position error | Coupling lag under load; must stay well under 0.9° (A, B) | None | None | None |
| Heat | Motors in air, no change | Motors in air, no change | Motor heat leaves through its mount to the wall; needs low current and a temperature sensor | As C; built for it |
| Outgassing inside | None added | Seal grease | Motor lacquer, bearing grease, cable insulation | Low by design |
| Cost and lead time | Highest of the four for three units; quote needed | Lowest | Low: the motors already planned, plus brackets | High; quote needed |
| Wall crossings | 3 rotary + filament | 3 rotary + filament | 16 motor conductors + filament; the motor sensors share the I²C lines already crossing | As C |
| Like a flight printer? | No: a ground-test fixture | No | Yes: in orbit the motors sit in vacuum, or in cabin air without buoyant convection, and must shed heat by conduction | Yes |
| Changes to documents | PR-VAC-03 reworded | PR-VAC-03 reworded | PR-ARC-03, PR-VAC-03, the paper's testbed section, the CAD | As C |

The filament crossing is a sliding seal in every option except one where the
spool also goes inside. That is possible for a small spool (a 1 kg spool is
about 200 mm across, and the chamber is 300 mm inside) and removes the last
moving crossing. It is left as a variant here.

## 4. Heat for option C

At standstill both phases carry current, so a motor dissipates about
P = 2·I²·R. For common NEMA 17 motors at rated current that is several
watts. Since the loads in section 2 need only a fraction of rated torque, and
P falls with the square of the current, running at about 30 % of rated
current cuts dissipation to about a tenth. The TMC2209 current is set by its
reference voltage, so this needs no firmware change.

Heat then flows through an aluminium mount to the chamber wall, which is
temperature-controlled anyway (PR-THM-01). A mount with a 42 × 42 mm face
and 5 mm thick has a conductance of about 70 W/K. The limits are the
contact resistances and the path from winding to case, not the mount. That
is why the decision needs a test, not only this estimate.

**Temperature sensing.** The pin plan has one spare signal (spec section 8),
so four new analogue channels do not fit. An I²C temperature sensor on each
motor case uses the existing bus. The addresses 0x48–0x4B are free on it
(spec section 3). Its readings would join the thermal checks of spec
section 5.

## 5. Recommendation

Choose **C**, motors inside and cooled by conduction, if one motor passes the
test below. If it fails, fall back to **A** for A and B. Z moves slowly and
tolerates 4.5°, so its coupling is less demanding.

C is the cheapest option, adds no moving seal, and is the only one that tests
a problem a flight printer actually has. It costs four sensors, sixteen
conductors through the electrical feedthrough, and changes to PR-ARC-03, the
paper and the CAD.

B is not recommended. It is cheap, but it puts a wearing leak into the
budget of section 2, and it is no more representative than A.

**Contamination.** In vacuum printing tests, the molecular contamination
measured came mostly from the printer's own components rather than from the
polymer (Quinn et al., CEAS Space Journal, 2021). With C, the motors become
the largest such source inside the chamber, so their grease and insulation
must be chosen for vacuum: bearings relubricated with a vacuum grease, and
wire insulation and varnish with a known outgassing record (ASTM E595 values
where they exist). This narrows the gap between C and D. If the planned
motors cannot be prepared this way, D is the version of C to quote.

**Test to decide.** In a chamber at the sweep's lowest pressure, 10⁻³ mbar
(PR-VAC-06), where gas conduction no longer helps and cooling is at its
worst, mount one NEMA 17, prepared as above, on the planned
bracket, bolted to a plate held at the wall's working temperature. Run it at
the planned current on a duty cycle like a print, for 4 h. Record the case
temperature with a thermocouple, and the torque margin by commanding the
firmware's maximum acceleration against the expected load at the end.

- **Pass:** the case stays below the motor's rated temperature with a margin
  (TBD from the datasheet), and there are no missed steps.
- **Fail:** choose A for A and B, and get quotes.

## 6. If C is chosen

- PR-ARC-03: "Every motor inside the chamber shall be cooled by conduction
  to the chamber wall, run at a current set for the load, use grease and
  insulation chosen for vacuum, and have its case temperature measured."
- PR-VAC-03: "Only electrical conductors and the filament shall cross the
  chamber wall."
- PR-VAC-01: add the print time and the allowed pressure rise.
- A new thermal check for motor case temperature in spec section 5, and the
  I²C sensors in spec section 3.
- The paper's testbed section: the sentence on motors outside and belts
  crossing the boundary.
- The CAD: move the motors inside, onto the frame, and replace the shaft
  crossings with a sealed electrical feedthrough.

## 7. Change log

| Date | Change |
|---|---|
| 29 Dec 2026 | Draft. |
| 29 Dec 2026 | Contamination from the printer's own parts (option C needs vacuum grease and insulation); the deciding test moved to 10⁻³ mbar, the sweep's lowest pressure. |

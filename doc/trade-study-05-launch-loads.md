# Trade study 05: the launch load case

**Status:** draft, 29 Dec 2026. Closes open item 5 of
[printer-requirements.md](printer-requirements.md) once the Printer team
agrees. Owner: Printer. Reviewer: Lead.

## 1. The problem

The testbed will not fly. PR-STR-02 asks only that the frame be assessed
against launch loads by analysis, so the paper can say how far the design is
from one that could fly. The load case is TBD. This study chooses one, from
published launch environments, and says how the Fusion analysis applies it.

## 2. What the launch environments say

**Mass.** Trade study 06 estimates about 23 kg for the printer with a ribbed
aluminium chamber, including a 20 % margin, and up to 44 kg with stainless
steel, without the pump. In orbit the vacuum is free, so the pump would not
fly. We take 20–60 kg as the mass class.

**SpaceX Rideshare Payload User's Guide (Version 11, August 2026).**

- Minimum quasi-static test load factors for a 20–60 kg payload (Table 6-4):
  10.0 g axial; 16.6 g lateral on a circular interface, or 18.8 g on a
  4-point interface.
- No elastic natural frequency below 40 Hz in a fixed-base modal analysis,
  and a quality factor Q between 10 and 50 (section 4.1.1).
- Random vibration, maximum predicted environment (Table 4-6): 0.01 g²/Hz at
  20 Hz, 0.015 g²/Hz from 50 to 700 Hz, 0.03 g²/Hz from 800 to 925 Hz,
  0.00644 g²/Hz at 2,000 Hz; 5.57 g rms. Protoflight tests add 3 dB.
- Sine: 1.4 g axial and 1.5 g lateral, 5–100 Hz.
- Factors of safety (Table 5-1): 1.10 on yield, 1.25 on ultimate for flight.

**NASA GSFC-STD-7000B (GEVS, 2021).**

- Component random vibration, qualification, up to 22.7 kg (Table 2.4-3):
  0.026 g²/Hz at 20 Hz, rising at 6 dB/octave to 0.16 g²/Hz from 50 to
  800 Hz, falling at 6 dB/octave to 0.026 g²/Hz at 2,000 Hz; 14.1 g rms.
  Above 22.7 kg the 50–800 Hz level may be reduced to 0.16 × (22.7 / W).
- Factors of safety (Table 2.2-3): for metals, 1.25 on yield and 1.4 on
  ultimate, when the structure is tested. **If it is qualified by analysis
  only, positive margin must be shown with 2.0 on yield and 2.6 on
  ultimate.**

**From random vibration to a static load.** Miles' equation gives the rms
acceleration of a single mode at frequency fₙ with quality factor Q, under an
input of spectral density ASD(fₙ):

g_rms = √(π/2 · fₙ · Q · ASD(fₙ)),

and the usual design load is 3 g_rms, the "3σ" load (NASA GSFC FEMCI). It
assumes one mode and a flat input near it, and it often overestimates (NASA
NTRS). For a first estimate it is the standard tool.

## 3. What the two random environments mean for this frame

For a 25 kg printer, Q = 10, and a first mode at 100 Hz:

| Environment | ASD at 100 Hz | g rms | 3σ load |
|---|---|---|---|
| Rideshare MPE + 3 dB (protoflight) | 0.03 g²/Hz | 6.9 | 21 g |
| GEVS component qualification, mass-reduced | 0.16 × 22.7 / 25 = 0.145 g²/Hz | 15.1 | 45 g |

At 200 Hz both rise by √2, since the input is flat there. Two points follow:

- On the component spectrum the random load is larger than the quasi-static
  factors (10 g and 18.8 g), so it sizes the structure.
- The choice of environment changes the load by a factor of two. The
  rideshare spectrum applies to a whole payload on its own adapter. GEVS
  applies to a component inside a spacecraft, which is the more likely home
  for a printer and the more conservative case.

## 4. Options

| | A. Rideshare only | B. GEVS component only | C. Envelope of both (recommended) |
|---|---|---|---|
| Quasi-static | 10 g axial, 18.8 g lateral | None given directly | 10 g axial, 18.8 g lateral |
| Random | MPE + 3 dB, Miles | Qualification, mass-reduced, Miles | The larger of the two at each mode |
| Frequency | No mode below 40 Hz | None given | No mode below 40 Hz |
| Factors of safety | 1.10 / 1.25 (assume a test) | 2.0 / 2.6 (analysis only) | 2.0 / 2.6, because PR-STR-02 is analysis only |
| What the paper can claim | "Would meet a rideshare launch as a free-flyer" | "Would meet a typical component environment" | Both |

## 5. Recommendation

Choose **C**. The load case for PR-STR-02:

| Case | What is applied | Pass |
|---|---|---|
| LC1, modes | Fixed-base modal analysis at the chamber's mounting feet | No mode below 40 Hz; target 100 Hz for margin |
| LC2, quasi-static | 10 g axial; 18.8 g in each lateral direction; each case on its own (combination rules TBC from the guide's table notes) | Positive margin with FS 2.0 yield, 2.6 ultimate |
| LC3, random | For each mode with significant mass participation, 3σ Miles load from the larger of the two spectra at that frequency, Q = 10; applied as a static body load in that mode's direction | As LC2 |
| LC4, sensitivity | LC3 with Q = 20 | Report only |

Margin of safety, as usual: MS = allowable / (FS × applied) − 1 > 0, with
the yield and ultimate allowables of the alloy chosen.

**Launch configuration.** The analysis is of the printer as it would launch:

- **Launch locks on the carriage, the gantry and the bed.** The motors'
  detent torque does not hold a 0.5 kg bed at 18.8 g, and the Z screw does
  not self-lock (trade study 07). Without locks, the analysis is of
  mechanisms hammering their end stops, which it cannot model.
- **Bolted joints, not T-nuts on friction.** 2020 extrusion joints held by
  T-nuts rely on clamp friction. Each joint is checked for slip and
  separation at LC2 and LC3 loads, or pinned.
- **The viewport and feedthroughs** are bought parts. Their makers' shock and
  vibration ratings are recorded and compared with LC3 at the lid.
- **The pump is not included.** It stays on the ground.

**Tool.** CalculiX 2.24, driven by `cad/chamber_fe.py` (section 6).
Fusion's scripting interface can solve static stress studies only, through
its cloud, and gives no access to the result values, so it is not used for
these load cases.

## 6. Results

`cad/chamber_fe.py` builds the printer as it would launch from the CAD
skeleton's dimensions and runs every load case above. It also runs LC0, the
chamber under one atmosphere, for trade study 06. The model:

- chamber walls, lid, floor and ribs as 8-node shells on their mid-surfaces;
- the 2020 frame as beams with the profile's area and bending inertia
  (Misumi HFS5-2020: 183 mm², 7,420 mm⁴), on four G10 standoffs on the floor;
- everything else as point masses where it is mounted, with the launch locks
  in place; heaters, insulation and tubing spread over the walls;
- fixed at four feet under the floor corners (20 mm as first drawn, 50 mm
  bosses since 31 Dec 2026, see "The mounting foot");
- 19.0 kg as drawn, which matches the 18.9 kg of trade study 06.

For LC3 the printer is treated as two subsystems, each with its own modal
run: the frame on its standoffs, and the chamber carrying the frame's mass
at the standoff feet. Each takes the 3σ Miles load of its own dominant mode
in each direction, and the two loads are applied together. The GEVS
component spectrum is the larger of the two everywhere that matters.

Allowables: 6061-T6 minimum 240 MPa yield and 290 MPa ultimate; 6063-T5
minimum 97 and 140 MPa; G10 240 MPa ultimate, the low end of distributors'
ranges.

**As drawn:** 5 mm lid, 15 mm ribs, 20 mm standoffs, 6063-T5 frame.

| Case | Result | Pass? |
|---|---|---|
| LC1 | First mode 58.5 Hz, the frame swaying on its standoffs | Yes, above 40 Hz; below the 100 Hz target |
| LC2 | Lowest margin +0.61, the standoffs at 18.8 g in X | Yes |
| LC3, Q = 10 | Standoffs −0.20, frame −0.14 on yield (X); chamber −0.02 on ultimate (Y) | **No** |
| LC0 | The viewport moves 0.99 mm; chamber margin +0.13 on yield | **No**: limit 0.25 mm |

**Variants** (one change at a time, from the drawn design):

| Change | Effect |
|---|---|
| Lid 10 mm | Viewport 0.20 mm: passes LC0, for +1.3 kg |
| Ribs 40 mm, lid 5 mm | Viewport 0.48 mm: not enough alone |
| Standoffs 30 mm | Standoffs pass LC3 (+1.12); the frame becomes the weak part (−0.24 against 6063-T5 minimums) |
| Standoffs 40 mm | As 30 mm; little more gained |

**Proposed:** 10 mm lid, 30 mm ribs, 30 mm G10 standoffs, frame in 6061-T6.
The model is then 20.9 kg.

| Case | Result | Pass? |
|---|---|---|
| LC0 | Viewport 0.167 mm; chamber 68 MPa, margin +0.76 on yield | Yes |
| LC1 | First mode 68.9 Hz | Yes |
| LC2 | Lowest margin +1.34, the chamber at 18.8 g in X | Yes |
| LC3, Q = 10 | Lowest margins: chamber +0.04 on ultimate (X), frame +0.75, standoffs +1.13 | Yes, narrowly for the chamber |
| LC3, Q = 20 | Chamber −0.26 on ultimate (X), −0.24 (Y), −0.05 (Z); frame +0.24; standoffs +0.50 | Sensitivity only |

**Where the chamber is critical.** In LC3 the highest chamber stress is in
the floor, around the standoff feet. In this model a beam meets the shell at
a single node, so the foot was modelled again in detail (below).

**What the frame alloy means.** 2020 extrusion is commonly 6063-T5. Against
its *minimum* allowables the frame fails LC3. The proposal is to buy the
profile in 6061-T6 (or to show, from the supplier's certificate, that its
6063 lot is well above the minimum).

### The standoff foot in detail

`cad/foot_fe.py` models one corner of the floor in solid elements: a 95 ×
95 mm patch of the 5 mm floor, the pad, and the G10 standoff, meshed with
gmsh in 10-node tetrahedra, 1.5 mm at the foot. The cut edges of the patch
move as the whole-printer model says they do (CalculiX `*SUBMODEL`). The top
of the standoff carries the force the frame puts into it, taken from a run
of the frame alone on fixed feet. No moment is applied at the top, so the
standoff is a cantilever. The frame's resistance to rotation, which lowers
the moment at the foot, is left out, so the moment at the seat is
overstated (by about half). All four corners are run, in X, Y and Z, at
Q = 10 and 20.

**The joint modelled:**

- a pad 50 mm across and 12 mm high, machined in one piece with the floor,
  with a 3 mm fillet at its base: no weld, and no hole through the floor;
- the standoff, 30 mm G10 with a 9 mm bore, sitting on the pad;
- one M8 A4-80 bolt down through the standoff into a 1.5D (12 mm) helical
  insert in a blind hole in the pad, 14 mm deep, leaving 3 mm of floor
  under it;
- the seat bonded in the model, which holds while the preload keeps it
  closed (checked by hand, below).

**Results, Q = 10, worst corner** (the pad and floor peaks are clear of the
mounting foot; the margins are on ultimate, which governs):

| Case | Pad, at the fillet | Floor, next to the pad | Floor, over the mounting foot |
|---|---|---|---|
| X | 88 MPa, +0.27 | 81 MPa, +0.38 | Lower than the pad |
| Y | 86 MPa, +0.30 | 79 MPa, +0.41 | Lower than the pad |
| Z | 107 MPa, +0.04 | — | 117 MPa, **−0.05** (+0.03 on yield) |

At Q = 20 the pad is −0.20 and the floor over the foot −0.31, in Z. A
finer mesh (1.1 mm) changes these results by 2 % in X and Y, and by up to
8 % in Z; the table gives the finer values.

**The seat and the bolt** (hand check in the same script):

| Item | Worst case | Result |
|---|---|---|
| Moment at the seat (cantilever) | X, Q = 20 | 36 N·m |
| Preload to keep the seat closed | X, Q = 20 | 9.9 kN against 11.5 kN, the lowest preload: margin +0.16 (+0.65 at Q = 10) |
| Bolt tension, the highest preload plus the load | Z, Q = 20 | 21.9 kN, at the bolt's proof load (22.0 kN); 29.3 kN ultimate |
| G10 under the seat | X, Q = 20 | 44 MPa, against 415 MPa flatwise compressive strength |
| G10 standoff | X, Q = 10 | 12 MPa, margin +6.7 |

The preload is 70 % of proof (15.4 kN) with ±25 % scatter for a torque
wrench. The bolt reaches its proof load only at the top of that scatter;
tightening with a calibrated wrench, or by torque and angle, keeps it below.

**What was compared:**

| Variant | Effect |
|---|---|
| No pad (the standoff straight on the 5 mm floor) | Floor 55–60 MPa in X and Y, 132 MPa in Z (margin −0.15). Lower in X and Y, but the 5 mm floor cannot hold the bolt's thread, so the bolt would go through the floor: a leak path. |
| A welded pad instead of one machined with the floor | The heat-affected zone limits the floor to 165 MPa ultimate (24 ksi, Aluminum Design Manual): margin −0.21 in X even at Q = 10 |
| The mounting feet under the standoffs instead of at the floor corners | Worse: the chamber's own inertia then enters the floor through a small foot right under the pad, which reaches 380–400 MPa. The global margins hardly change (chamber +0.04), and the first mode rises to 76 Hz. |

**What this means.** The joint itself passes at Q = 10: the pad, the seat,
the bolt and the standoff. What governs is the floor where the chamber is
held, over the corner of the mounting foot. The model holds the chamber by
four rigid 20 mm patches under the floor corners. That is a placeholder,
and a rigid patch with a sharp edge concentrates stress (its edge is a
singularity, left out of the table). The flight mounting interface is not
designed yet. It needs its own design and model before CDR, for example a
foot under each corner that spreads over a larger area, or a floor
thickened at the corners.

### The mounting foot

The foot was redesigned and both models were run again
(`FE_FOOT_W=50 FE_FOOT_BOSS=12`):

- each corner of the floor carries a boss on its underside, 50 mm square
  from the wall's mid-surface (about 52 mm from the outside corner) and 12
  mm deep, machined in one piece with the floor, with a 3 mm fillet where
  it meets the 5 mm floor;
- the boss's bottom face is the mounting face, bolted to the launch adapter
  into blind holes (helical inserts, as in the pad), so nothing passes
  through the floor;
- the standoff's pad now stands over the boss, so the frame's load goes
  straight down into the mount instead of across the 5 mm floor.

In the local model the boss's bottom face is the fixed face, so the rigid
patch's sharp edge is now 12 mm below the floor (its edge band is still
left out of the table, as before). The whole-printer model holds the same
50 mm patches.

**Results, local model, all four corners** (margins on ultimate, which
governs; 1.5 mm mesh):

| Part | Q = 10 | Q = 20 |
|---|---|---|
| Boss, at its centre under the standoff (Z) | 52 MPa, +1.14 | 74 MPa, +0.51 |
| Floor, next to the pad (Z) | 47 MPa, +1.40 | 66 MPa, +0.69 |
| Pad, at the fillet (Z) | 45 MPa, +1.46 | 64 MPa, +0.74 |
| Standoff (X) | 12 MPa, +6.9 | 17 MPa, +4.5 |

X and Y are lower than Z everywhere. The seat and bolt checks are as
before: the preload keeps the seat closed with margin +0.16 at Q = 20 in X,
and the bolt reaches 21.9 kN at the top of the torque scatter in Z at
Q = 20, so the calibrated wrench is still needed.

**Results, whole printer** (proposed sizes and these feet):

| Case | Result | Pass? |
|---|---|---|
| LC0 | Viewport 0.169 mm; chamber +0.62 on ultimate | Yes |
| LC1 | First mode 76.3 Hz (was 68.9) | Yes |
| LC2 | Lowest margin +3.15, the frame in X | Yes |
| LC3, Q = 10 | Frame +0.88, standoffs +0.97, chamber +1.09 | Yes |
| LC3, Q = 20 | Frame +0.33, standoffs +0.39, chamber +0.48 | Yes |

The stiffer mount raises the chamber's own modes, so its Miles load rises
(X 128 g against 107 g at Q = 10), but the floor around the standoffs is no
longer the weak part. In this model the standoff's foot node is inside the
fixed patch, so the floor there is checked by the local model only.

**Cost:** four bosses add about 0.36 kg, and the floor is machined from a
plate at least 29 mm thick (12 mm pad, 5 mm floor, 12 mm boss).

**What this means.** With this mount every part passes LC1–LC3 at Q = 10,
and at Q = 20 as well. What is left is the launch adapter itself (its bolt
pattern and stiffness), which the rideshare provider's interface sets; a
flexible adapter would lower the chamber's loads and is not counted.

## 7. Document changes

- PR-STR-02: "The printer, in its launch configuration, shall show positive
  margin with factors of safety 2.0 on yield and 2.6 on ultimate for load
  cases LC1–LC3 of trade study 05, and no mode below 40 Hz."
- New: "The carriage, gantry and bed shall have launch locks." (Flight
  only; the testbed does not need them, but the analysis assumes them.)
- The paper's limitations: the launch claim is by analysis only, with the
  GEVS analysis-only factors of safety.
- From the results (section 6): frame profile in 6061-T6; G10 standoffs of
  30 mm diameter, with a 9 mm bore; lid 10 mm with 30 mm ribs (trade study
  06). The CAD skeleton takes these when they are agreed.
- The standoff foot: a pad 50 mm across and 12 mm high, machined with the
  floor (not welded), 3 mm fillet; one M8 A4-80 bolt into a 1.5D helical
  insert, tightened to 15.4 kN with a calibrated wrench.
- The flight mounting interface of the chamber: a 50 mm square boss,
  12 mm deep, under each floor corner, machined with the floor, 3 mm
  fillet, bolted to the adapter into blind helical inserts. Open: the
  adapter's bolt pattern, from the rideshare provider's interface.

## 8. Sources

- SpaceX, Rideshare Payload User's Guide, Version 11, August 2026,
  <https://storage.googleapis.com/rideshare-static/Rideshare_Payload_Users_Guide.pdf>
  (tables 4-6, 5-1, 6-4; section 4.1.1)
- NASA GSFC-STD-7000B, General Environmental Verification Standard, 2021,
  <https://standards.nasa.gov/sites/default/files/standards/GSFC/B/0/gsfc-std-7000b_signature_cycle_04_28_2021_fixed_links.pdf>
  (tables 2.2-3, 2.4-3)
- Miles' equation and the 3σ load: NASA GSFC FEMCI, Simmons,
  <https://femci.gsfc.nasa.gov/workshop/2001/posters/simmons/Simmons_MilesEquation.pdf>
- Limits of Miles' equation: NASA NTRS 20190027547,
  <https://ntrs.nasa.gov/api/citations/20190027547/downloads/20190027547.pdf>
- Aluminium allowables: 6061-T6 and 6063-T5 typical and minimum values, ASM
  data via Aerospace Metals, <https://www.aerospacemetals.com/wp-content/uploads/2023/06/Aluminum-6061-T6-6061-T651.pdf>
  and <https://www.aerospacemetals.com/wp-content/uploads/2023/06/Aluminum-6063-T5.pdf>;
  Wikipedia, 6063 aluminium alloy (minimums), <https://en.wikipedia.org/wiki/6063_aluminium_alloy>
- G10: Polymershapes Acculam Epoxyglas G10/FR4 datasheet,
  <https://www.polymershapes.com/wp-content/uploads/2020/04/Polymershapes_Accurate_DataSheet-Acculam-Epoxyglas-G10-FR4.pdf>
- Solver: CalculiX, <http://www.calculix.de/>; mesher: gmsh, <https://gmsh.info/>
- Welded 6061-T6, 24 ksi ultimate: Aluminum Association, Aluminum Design
  Manual 2015 errata, <https://www.aluminum.org/sites/default/files/2021-10/ADM2015Errata%239.pdf>;
  ESAB, "How to pass the tensile test with 6061-T6 aluminum",
  <https://esab.com/us/nam_en/esab-university/blogs/how-to-pass-the-tensile-test-with-6061-t6-aluminum/>
- G10 flatwise compressive strength above 415 MPa: the Polymershapes
  Acculam datasheet above
- M8 helical insert, 1.5D = 12 mm: E-Z Lok, <https://www.ezlok.com/ezcoil-insert-40815>
- Bolt: ISO 3506-1, stainless steel fasteners, property class A4-80 (0.2 %
  proof stress 600 MPa)

## 9. Change log

| Date | Change |
|---|---|
| 29 Dec 2026 | Draft. |
| 30 Dec 2026 | Stainless mass from the updated budget of trade study 06 (44 kg). |
| 30 Dec 2026 | Results: the load cases run in CalculiX (`cad/chamber_fe.py`). As drawn the printer fails LC3 and LC0; a 10 mm lid, 30 mm ribs, 30 mm standoffs and a 6061-T6 frame pass every case at Q = 10. |
| 30 Dec 2026 | The standoff foot modelled in detail (`cad/foot_fe.py`): the pad, seat and bolt pass at Q = 10; the floor over the mounting foot is at −0.05 in Z, so the mounting interface is a new open item. |
| 31 Dec 2026 | The mounting foot redesigned as a 50 mm boss under each corner, machined with the floor: every part passes at Q = 10 (lowest +0.88, the frame) and at Q = 20 (lowest +0.33). |

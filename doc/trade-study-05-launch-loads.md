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

**Tool.** Fusion Simulation runs both the modal and the static stress
studies. LC3 needs the modal results first, so the order is LC1, LC3, LC2.

## 6. Document changes

- PR-STR-02: "The printer, in its launch configuration, shall show positive
  margin with factors of safety 2.0 on yield and 2.6 on ultimate for load
  cases LC1–LC3 of trade study 05, and no mode below 40 Hz."
- New: "The carriage, gantry and bed shall have launch locks." (Flight
  only; the testbed does not need them, but the analysis assumes them.)
- The paper's limitations: the launch claim is by analysis only, with the
  GEVS analysis-only factors of safety.

## 7. Sources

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

## 8. Change log

| Date | Change |
|---|---|
| 29 Dec 2026 | Draft. |
| 30 Dec 2026 | Stainless mass from the updated budget of trade study 06 (44 kg). |

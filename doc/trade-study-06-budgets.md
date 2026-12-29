# Trade study 06: envelope, mass and power

**Status:** draft, 29 Dec 2026. Closes open item 6 of
[printer-requirements.md](printer-requirements.md) once the Printer team
agrees. Owner: Printer. Reviewers: Lead, Chip.

## 1. The problem

PR-ENV-02 asks the printer to fit through a laboratory door and on one bench,
with the envelope TBD. Nothing yet adds up the machine's mass or power. This
study builds the three budgets from the CAD skeleton
(`cad/printer_skeleton.py`, values from `data/printer_params.json`) and the
other trade studies. It uses them to choose the chamber's material and wall.

Every value marked *assumed* is a placeholder until the part is chosen. The
budgets carry a 20 % margin for that.

## 2. Envelope

From the CAD skeleton:

| Item | Size (mm) |
|---|---|
| Frame, outside | 240 × 240 × 260 |
| Chamber, outside (5 mm wall, ribs not counted) | 310 × 310 × 386; the motors inside need 58 mm above and below the frame |
| Chamber, inside | 300 × 300 × 376, about 34 L |
| On the lid | Viewport and the camera above it (trade study 04): about 80 mm high |
| Beside the chamber | Extruder motor, filament spool (a 1 kg spool is about 200 mm across), electronics box |
| Separate | Vacuum pump on the floor, on a hose |

The bench footprint is about 600 × 400 mm, and the height about 470 mm. A
door built to the US accessibility standard has at least 813 mm of clear
width (ADA). The printer passes through such a door in any orientation, with
room to spare. **The lab's actual door and bench are measured before PDR**,
since local codes differ.

## 3. The chamber wall

The chamber is the largest single mass, and its wall has to hold one
atmosphere. For a flat square panel of side a = 300 mm and thickness t under
p = 0.101 MPa, plate theory (Roark's Formulas for Stress and Strain, flat
plates under uniform load) gives:

| Edges | Peak stress | Centre deflection |
|---|---|---|
| Simply supported | 0.287·p·(a/t)² | 0.0444·p·a⁴ / (E·t³) |
| Clamped | 0.308·p·(a/t)², at the edge | 0.0138·p·a⁴ / (E·t³) |

For 5 mm walls:

| Material | Peak stress | Deflection, simply supported to clamped | Mass of the chamber |
|---|---|---|---|
| Aluminium 6061-T6 (E = 69 GPa, yield 276 MPa) | 105–112 MPa | 1.3–4.2 mm | 3,393 cm³ × 2.70 g/cm³ = **9.2 kg** |
| Stainless 304 (E = 193 GPa, yield about 215 MPa) | 105–112 MPa | 0.5–1.5 mm | 3,393 cm³ × 8.0 g/cm³ = **27.1 kg** |

The deflection is close to the wall thickness, where linear plate theory
overstates it, so these are bounds, not predictions. Two things follow:

- Stress is not the problem in either material.
- Deflection is. A lid that moves by millimetres at every pump-down moves the
  camera (trade study 04) and anything mounted to the wall. Doubling the
  aluminium wall to 10 mm cuts the stress by four and the deflection by eight
  (to under 0.6 mm), and doubles the mass to about 18 kg. Ribs on a 5 mm wall
  do the same for less mass.

The finite-element check (trade study 05, section 6, LC0) sets the final
thickness and ribs, against a deflection limit at the lid of 0.25 mm (one
camera pixel; TBC with Vision). With the drawn 5 mm lid and 15 mm ribs, the
viewport moves 0.99 mm and the walls reach 106 MPa, which agrees with the
plate estimates above. Deeper ribs alone do not reach the limit (0.48 mm with
40 mm ribs). A 10 mm lid with 30 mm ribs gives 0.167 mm and 68 MPa, for
about 1.9 kg more, including the thicker standoffs the launch case needs.

## 4. Mass budget

With a 5 mm aluminium chamber, motors inside (trade study 01, revised):

| Item | Mass (kg) | Basis |
|---|---|---|
| Chamber, 5 mm 6061, with ribs | 9.2 | CAD volume 3,393 cm³, without the feedthroughs |
| Frame, 2.64 m of 2020 extrusion | 1.3 | CAD; 0.50 kg/m (Misumi HFS5-2020) |
| Gantry rails and carriages | 1.0 | Assumed |
| Bed, 140 × 140 × 10 mm aluminium | 0.5 | CAD |
| Motors, A, B, Z and E | 1.2 | Assumed 0.3 kg per NEMA 17, 40 mm long |
| Hot end and carriage | 0.3 | Assumed |
| Z screw and nut | 0.2 | Assumed |
| Viewport, electrical and fluid feedthroughs | 1.5 | Assumed |
| Heaters, insulation (PR-THM-05), wiring | 1.0 | Assumed |
| Cooling loop on the printer: cold blocks, tubing, coolant | 0.5 | Assumed (trade study 03) |
| Cameras and LED ring | 0.2 | Assumed |
| Electronics box: Boolean Board, drivers, relays, supply | 2.0 | Assumed |
| **Total** | **18.9** | |
| **With 20 % margin** | **23** | |
| With 10 mm walls instead | 33, with margin | |
| With 5 mm stainless instead | 44, with margin | |

The pump is not in the total: it does not sit on the bench, and would not
fly. An Edwards RV3, which reaches 2 × 10⁻³ mbar, weighs about 25 kg (Edwards
data).

## 5. Power budget

| Load | Warm-up and pump-down (W) | Printing at 1 mbar, pump off (W) | Printing at 10⁻³ mbar, pump on (W) | Basis |
|---|---|---|---|---|
| Bed | 360 | 40 | 40 | `bed_power_warmup`; 40 W hold in vacuum (spec 2.2) |
| Hot end | 40 | 20 | 20 | `hot_end_power`; average assumed half |
| Chamber walls | 80 | 50 | 50 | `chamber_wall_power_max`; hold assumed |
| Motors, 4 at reduced current | 2 | 4 | 4 | Trade study 01 |
| Boolean Board | 5 | 5 | 5 | Assumed |
| Cooling loop: pump and radiator outside | 10 | 10 | 10 | Assumed; the published printer used a small pump and a 120 mm radiator |
| LED ring and cameras | 2 | 2 | 2 | Assumed; cameras about 0.14 W |
| Vacuum pump | 450 | 0 | 450 | RV3, single phase, 50 Hz (Edwards) |
| **Total** | **about 950** | **about 130** | **about 580** | |

At 230 V, 950 W is about 4.1 A, so one ordinary mains socket carries it.

**Warm-up time.** Heating the walls alone from 20 to 60 °C needs
m·c·ΔT = 9.2 kg × 900 J/kg·K × 40 K ≈ 330 kJ for an aluminium chamber, or
a little over an hour at 80 W, before losses. The stainless chamber needs
about 540 kJ, almost two hours. Every campaign run pays this.

**In orbit**, without the pump, the budget is the printing column: about
130 W. For comparison, the published PEEK printer drew about 45 W to print
and 50 W to hold its vacuum (Kühn-Kauffeldt et al., 2024).

**The pump during a print.** At the 10⁻³ mbar point of the sweep the pump
runs while the printer prints (PR-VAC-06). Its vibration reaches the
accelerometer and acoustic channels used for clog detection. The pump stays
on the floor, connected by a flexible bellows hose. Clog-detection results at
that pressure are compared with a pump-off run.

## 6. Options and recommendation

| | A. 5 mm aluminium with ribs | B. 10 mm aluminium | C. 5 mm stainless |
|---|---|---|---|
| Printer mass, with margin | About 23 kg | 33 kg | 44 kg |
| Lid deflection | Set by the ribs | Under 0.6 mm | 0.5–1.5 mm |
| Wall warm-up | A little over an hour | Over two hours | Almost two hours |
| Outgassing | Good when clean | Good when clean | Best; the usual chamber material |
| Machining | Easy | Easy | Harder; welded |
| Handling in the orientation tests (trade study 07) | Lightest | Heavier by about 40 % | Heaviest; a hoist or a turning fixture |

Choose **A**, a 5 mm aluminium chamber with ribs, with the lid at 10 mm and
the ribs 30 mm deep, which keeps the lid within 0.25 mm (section 3). That
adds about 1.9 kg, so the printer is about **25 kg** with margin, at the
limit proposed for PR-ENV-02 below; the mass margin is therefore used up. It is the lightest, warms fastest, and keeps
the orientation tests easiest to handle. Stainless is
the better vacuum material, but at 1 mbar to 10⁻³ mbar clean aluminium is
adequate, and the mass costs every orientation test.

## 7. Document changes

- PR-ENV-02: "The printer, without its pump, shall fit within 600 × 400 ×
  470 mm on the bench and weigh no more than 25 kg."
- New: "The chamber wall shall deflect no more than 0.25 mm at the camera
  window between vented and evacuated" (TBC with Vision).
- New: "The vacuum pump shall stand off the bench, connected by a flexible
  hose."
- `data/printer_params.json`: add `mass_max` and `power_peak` (targets).

## 8. Sources

- 2020 extrusion: Misumi HFS5-2020, 0.50 kg/m,
  <https://uk.misumi-ec.com/vona2/detail/110302245270>
- Door width: US Access Board, ADA Standards, chapter 4,
  <https://www.access-board.gov/ada/chapter/ch04/>
- Pump: Edwards RV rotary vane pumps, ultimate pressure, power and mass,
  <https://www.edwardsvacuum.com/ru/our-products/oil-sealed-pumps/rv-rotary-vane>
- Plates under pressure: Roark's Formulas for Stress and Strain, flat plates
- PEEK printer power: Kühn-Kauffeldt et al., Progress in Additive
  Manufacturing, 2024, <https://pmc.ncbi.nlm.nih.gov/articles/PMC12267327/>
- Cooling loop of the published printer: Kühn-Kauffeldt et al., Scientific
  Reports, 2025, <https://pmc.ncbi.nlm.nih.gov/articles/PMC12304254/>

## 9. Change log

| Date | Change |
|---|---|
| 29 Dec 2026 | Draft. |
| 30 Dec 2026 | Figures from the CAD after the trade studies: with the motors inside, the chamber is 386 mm tall (34 L inside) and the ribbed aluminium chamber 9.2 kg; totals, warm-up and the PR-ENV-02 height updated. The recommendation is unchanged. |
| 30 Dec 2026 | Chamber wall from the finite-element check of trade study 05: 10 mm lid and 30 mm ribs to meet 0.25 mm at the viewport; the printer is then about 25 kg with margin. |

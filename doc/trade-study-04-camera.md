# Trade study 04: the cameras, inside the chamber or behind a window

**Status:** draft, 29 Dec 2026. Closes open item 4 of
[printer-requirements.md](printer-requirements.md) once the Printer and
Vision teams agree. Owner: Printer. Reviewers: Vision, Chip.

## 1. The problem

The printer has two cameras looking down at the bed (spec section 3):

| Camera | What it gives | Interface |
|---|---|---|
| OV7670 | The layer image, 320 × 240 grey windows cut from 640 × 480 | Parallel bus on PMODC, SCCB on the I²C bus |
| MLX90640 | A 32 × 24 thermal image once per layer | I²C, address 0x33 |

PR-CAM-06 leaves open whether they sit inside the chamber, or outside behind a
window that "does not fog or move". The two cameras answer this question
differently, because they see different light.

## 2. Constraints

**Temperature.** The chamber walls run at 60 °C (checklist H5).

- The OV7670 is specified to operate from −30 to 70 °C, but gives a stable
  image only from 0 to 50 °C (OmniVision preliminary datasheet). Inside the
  chamber it would sit above that range. Its dark level and noise would then
  drift with the wall temperature, and the inspection model relies on images
  that look the same every time (PR-CAM-04, checklist V4).
- The MLX90640 is specified from −40 to 85 °C, at under 23 mA from 3.3 V
  (Melexis datasheet). 60 °C is inside its range.

**Self-heating in vacuum.** A camera board in vacuum loses its heat only by
radiation and through its mount. Small cameras in vacuum overheat unless they
have a conductive path or a little gas (the STUDIO balloon camera work, arXiv
2012.14215). The OV7670 draws about 60 mW and the MLX90640 under 80 mW.
Both are small, but the regulators and the board add to that, and the mount
must carry it to the wall.

**Outgassing near optics.** Plastic lenses, lens adhesives, and the
electrolytic capacitors common on camera modules outgas in vacuum. NASA
practice avoids electrolytics and keeps outgassing sources away from optics
(NASA NTRS 20190030468, 20120006639). Whatever outgasses near a lens can end
up on it.

**What a window passes.**

- Ordinary glass passes visible light, so the OV7670 can see through it.
- Glass and acrylic block long-wave infrared (8–14 µm), which is the band
  the MLX90640 measures. A thermal camera behind glass sees the glass, not
  the part. Infrared windows are germanium or zinc selenide; germanium
  becomes nearly opaque near 100 °C (Optris).

**What a window must not do.** It must not fog, meaning collect a film from
what outgasses in the chamber. Deposits form on the coldest surfaces, and
heated viewports are the usual cure (Riber). Heating has a limit: insulation
around a heated window can outgas onto it, and deposits drift towards cooler
surfaces nearby (US patent 5,129,994). It also must not move relative to the
bed between the calibration (checklist V5) and a print.

**Wall crossings.** The OV7670's parallel bus is about 14 conductors (8 data,
PCLK, HREF, VSYNC, XCLK, power, ground; SCCB shares the I²C pair). Inside the
chamber, all of them cross the wall. The MLX90640 needs only the I²C pair and
power, which already cross for the other sensors.

## 3. Window size and optics

The full 640 × 480 view covers the bed at 4 px/mm, so about 160 × 120 mm at
the bed, 200 mm below the camera (`cam_dist`). The half-angle across the
diagonal is atan(100 / 200) ≈ 27°. A window a distance d in front of a lens
with entrance pupil p needs a clear aperture of about p + 2·d·tan 27° ≈ p + d.
With p ≈ 2 mm and the window 25 mm in front of the lens, that is about
27 mm. A standard 40 mm class vacuum viewport (KF40 or CF40) is the
size to quote; its clear aperture is confirmed from the vendor.

A flat window of thickness t moves the focus by about t·(1 − 1/n), roughly
t/3 for glass. That is 1.7 mm for a 5 mm window, which the one-off focus
(checklist V3) absorbs. The calibration grid (V5) is imaged through the
window, so the window is part of the calibration.

**Lighting.** An LED ring outside the window would reflect off the glass
straight back into the lens. The ring therefore goes inside, on the lid,
around the window, and its two wires (PWM channel 15) cross the wall.

## 4. Options

| | A. Both inside | B. OV7670 outside behind glass, MLX90640 inside | C. Both outside, behind one zinc selenide window |
|---|---|---|---|
| OV7670 temperature | About 60 °C, above its stable-image range | Room temperature | Room temperature |
| MLX90640 | Sees the part directly | Sees the part directly | Through ZnSe, which passes long-wave infrared and some visible light |
| Outgassing near the lens | Lens, adhesive and capacitors in vacuum | MLX90640 only: a metal-can sensor, the cleanest of the parts | None inside |
| Fogging | Lens can collect deposits | The glass window can; heat it a few kelvin above the wall | As B, with a more delicate window |
| Wall crossings added | About 14 for the parallel bus | 2, for the LED ring | 2, for the LED ring |
| Cost | Lowest | One standard glass viewport | One ZnSe window, several times the cost; ZnSe is soft, and its dust is toxic if it breaks |
| Changes to the inspection | Images drift with wall temperature | None | Visible image tinted by ZnSe; recalibrate |

## 5. Recommendation

Choose **B**: the OV7670 outside, behind a heated glass viewport in the lid;
the MLX90640 inside, on the lid.

- The OV7670 stays in its stable-image range and out of the vacuum, so its
  images do not depend on the wall temperature. The inspection model sees the
  same kind of image on the testbed as in training.
- The MLX90640 has to see the part in long-wave infrared, and inside it needs
  no infrared window. It is rated to 85 °C and adds no wall crossings.
- Only two new conductors cross the wall, for the LED ring.

**Making the window meet PR-CAM-06.**

- **Fog:** a film heater on the viewport flange holds the window about 5 K
  above the wall (TBC), so it is not the coldest surface. The insulation
  near it uses low-outgassing materials (PR-VAC-04).
- **Movement:** the lid deflects under atmospheric pressure (trade study 06
  estimates a few millimetres for a flat 5 mm wall). The deflection repeats
  at every pump-down, so the calibration grid (V5) is imaged under vacuum at
  working temperature. The ambient-pressure point of the sweep (PR-VAC-06)
  needs its own grid image, because the lid is then flat.
- **Camera temperature:** the camera mounts to the lid through G10
  standoffs, so the 65 °C flange does not heat it past 50 °C. Checked in the
  test below.

## 6. Test

With the chamber at 1 mbar and 60 °C, the window heater on:

1. Image the calibration grid every 10 minutes for 4 h. Pass if the grid
   moves by less than one pixel, and the OV7670's case stays below 50 °C.
2. Print the acceptance job; then compare a grid image with one taken before.
   Pass if the contrast loss is under 5 % (TBC with Vision). That is the fog
   check.
3. Read the MLX90640 over the same 4 h; pass if no frame fails its status
   check and its die stays below 85 °C.

## 7. Document changes

- PR-CAM-06: "The layer camera shall sit outside the chamber and see the bed
  through a heated glass window. The window shall be kept warmer than the
  walls, and the calibration grid shall be imaged through it, under vacuum
  and at working temperature."
- New: "The thermal camera shall sit inside the chamber, with no window
  between it and the bed."
- PR-CAM-04: the LED ring sits inside, around the window.
- Checklist V5: imaged under vacuum at working temperature, and again at
  ambient pressure for that point of the sweep.
- Spec section 8: two conductors for the LED ring through the feedthrough.
- The CAD: a 40 mm class viewport in the lid, the camera above it on
  standoffs.

## 8. Sources

- OV7670 operating and stable-image ranges, power: OmniVision OV7670
  datasheet (preliminary, 2006),
  <https://www.fdi.ucm.es/profesor/mendias/das/docs/OV7670_2006.pdf>
- MLX90640 range and current: Melexis datasheet,
  <https://media.melexis.com/-/media/files/documents/datasheets/MLX90640-datasheet-melexis.pdf>
- Infrared windows: Optris, <https://optris.com/knowledge-library/infrared-windows/>
- Cameras in vacuum: STUDIO, arXiv 2012.14215,
  <https://arxiv.org/abs/2012.14215>
- Outgassing and parts in vacuum: NASA NTRS 20190030468 and 20120006639
- Heated viewports: Riber, <https://www.riber.com/product/heated-viewports/>
- Deposits on heated windows: US patent 5,129,994,
  <https://patentimages.storage.googleapis.com/44/d6/ae/625a5b16fe46d4/US5129994.pdf>

## 9. Change log

| Date | Change |
|---|---|
| 29 Dec 2026 | Draft. |

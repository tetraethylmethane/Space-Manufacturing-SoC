# Layer-inspection model

**Status:** draft architecture, 23 Dec 2026. Owner: Lead and Firmware.
Reviewers: Chip, Printer. Nothing here is trained or measured yet: sizes and
operation counts are computed from the layer shapes
(`util/net_budget.py`), and every run time is an estimate until the kernels
run on the core. Change this file through a pull request.

The model inspects each printed layer once, at the layer change, and says
whether it shows a defect. Its verdict is one of two that the FDIR layer
compares (the other is a classical image check, section 7) before the
printer corrects anything. It does not control the printer: heaters, motion
and the safety envelope are in [chip-printer-spec.md](chip-printer-spec.md)
and run whatever the model does.

## 1. Decisions

| Date | Decision | Why |
|---|---|---|
| 23 Dec 2026 | The data RAM is 48 KiB in every configuration. | With ECC the hardened builds have no more block RAM (build guide, BRAM budget). One firmware and one model run on the whole C0–C4 ladder. |
| 23 Dec 2026 | Weights are constants in the instruction RAM, not streamed from flash. | They are about 13 KB. In the instruction RAM they are covered by its ECC, scrubber and reload from flash; streamed from flash they would be unprotected between reads. The QSPI streamer stays for a larger model. |
| 23 Dec 2026 | The thermal camera is not a network input in this version. | Warping and cooling faults are covered by the classical check and the FDIR thermal residuals. It becomes an input of the global network only if warping accuracy falls short. |
| 23 Dec 2026 | Budget: at most 3 s per layer at 40 MHz, capture and classical check included. | A layer takes 30–60 s and the printer waits for the verdict with the nozzle parked. 40 MHz is the clock of the hardened builds. |

## 2. Constraints

| Item | Constraint |
|---|---|
| Core | Ibex RV32IMC (`RV32MFast`): no floating point, no SIMD. 40 MHz in C1–C3, 50 MHz in C0; C4 runs at 35 MHz because it does not meet timing at 40 MHz (24 Dec 2026). |
| Data RAM | 48 KiB for everything: stack (8 KiB), firmware data, activations. |
| Instruction RAM | 128 KiB for all code, constants and the weights. |
| Input | 320×240 greyscale, one byte per pixel, in the frame buffer at `0x0004_0000`. Read-only to the core and single-buffered: a frame is finished with before the next capture. |
| Classes | good, stringing, over-extrusion, under-extrusion, warping, layer shift. |
| Accuracy | At least 90 % after int8 quantization (proposal). |
| Arithmetic | Integer only, and bit-exact with the host reference (section 6). |
| Watchdogs | The system watchdog resets the SoC after 2 s without a kick, and in C4 a core outvoted for 100 ms is reset back into step. Inference therefore runs in chunks of at most 50 ms with a kick and a resync point between them. |
| Interrupts | The control loops run from timer interrupts and pre-empt inference. Inference keeps no long critical sections. |

## 3. Image resolution

What limits the inspection is pixels per millimetre, not the 320×240 count.
A camera that sees the whole 120×120 mm bed gets about 2 px/mm: a 0.4 mm
extrusion line is about one pixel wide, and a stringing strand is less. Line
texture (over- and under-extrusion) is then at the limit of what the image
can resolve, and stringing mostly below it.

The proposed answer is windowed capture: the OV7670 outputs a 320×240 window
of its 640×480 sensor, which doubles the density to about 4 px/mm over an
80×60 mm area. The firmware places the window over the layer's bounding box,
which it knows from the G-code. Each inference uses one window.

A part larger than one window is inspected one window per layer, the window
moving on each layer in a fixed rotation over the part, so every area is
checked every N layers for a part N windows large. Capturing every window on
every layer would multiply the pause (about 6 s for two windows) and break the
3 s budget. A layer whose verdict is not good keeps its window for the next
layer, so a defect is followed until it is resolved. The capture block already crops; the
sensor's window registers are still to be tried on a real camera. This needs
the Printer team's camera mount and field of view to match (open item 1).

## 4. Networks

Two small networks, because the six classes show in different ways: stringing
and extrusion faults are local texture, and warping and layer shift are the
shape of the whole part.

### 4.1 Patch network: good, stringing, over-extrusion, under-extrusion

Runs on 64×64 patches at full resolution, read straight from the frame
buffer, so the input is never copied. Patches tile the capture window without
overlap (stride 64): 5 × 4 = 20 patches for a full 320×240 window, the last
row placed at the bottom edge. Only patches that the layer's G-code covers
are run, so a small or sparse layer costs less. An overlapping tiling (stride
48) would need 35 patches, about 23.7 M MACs, which does not fit the budget.

| Layer | Output | MACs | Parameters |
|---|---|---|---|
| Conv 3×3, stride 2, 1→8 | 32×32×8 | 73,728 | 80 |
| Depthwise 3×3 + pointwise, 8→16 | 32×32×16 | 204,800 | 224 |
| Depthwise 3×3 stride 2 + pointwise, 16→32 | 16×16×32 | 167,936 | 704 |
| Depthwise 3×3 stride 2 + pointwise, 32→64 | 8×8×64 | 149,504 | 2,432 |
| Depthwise 3×3 stride 2 + pointwise, 64→64 | 4×4×64 | 74,752 | 4,800 |
| Global average pool, fully connected 64→4 | 4 | 256 | 260 |
| **Total** | | **670,976** | **8,500** |

Peak activation memory: 24 KiB (an 8 KiB input and a 16 KiB output in the
second layer).

### 4.2 Global network: good, warping, layer shift

Runs once per inference (one window) on the frame averaged over 4×4 blocks to 80×60, which
is computed while reading the frame buffer.

| Layer | Output | MACs | Parameters |
|---|---|---|---|
| Conv 3×3, stride 2, 1→8 | 30×40×8 | 86,400 | 80 |
| Depthwise 3×3 stride 2 + pointwise, 8→16 | 15×20×16 | 60,000 | 224 |
| Depthwise 3×3 stride 2 + pointwise, 16→32 | 8×10×32 | 52,480 | 704 |
| Depthwise 3×3 stride 2 + pointwise, 32→64 | 4×5×64 | 46,720 | 2,432 |
| Global average pool, fully connected 64→3 | 3 | 192 | 195 |
| **Total** | | **245,792** | **3,635** |

Peak activation memory: 14 KiB.

### 4.3 Verdict

- A patch class other than good counts when at least two patches agree above
  a per-class threshold. The per-patch results also give where on the part it
  is, which goes into the log.
- The layer's verdict is the most severe class found, in the order layer
  shift, warping, under-extrusion, over-extrusion, stringing.
- Confidence is the margin between the two highest logits, mapped to a
  probability by a table calibrated on the host.
- Output: the `L` telemetry record (layer, class, confidence, classical
  verdict, action), as in [chip-printer-spec.md](chip-printer-spec.md).

## 5. Memory

| Data RAM use | KiB |
|---|---|
| Stack | 8 |
| Firmware data (control, telemetry, G-code line, sensor history), estimated | 6 |
| Activations, ping-pong, the larger network's peak | 24 |
| Biases (int32), requantization multipliers, range-check bounds, patch results | 4 |
| Margin | 6 |
| **Total** | **48** |

If the margin is needed, running each depthwise and pointwise pair row by
row, without the buffer between them, brings the activation peak to about
16 KiB.

The weights (about 12 KB int8, plus the biases and multipliers above, which
are copied to the data RAM or read in place) go in the instruction RAM as a
generated C array, so they are part of the program image that the reload
from flash restores and checks.

## 6. Arithmetic

- int8 weights and activations, int32 accumulators, as in integer-only
  quantization (Jacob et al.) and TFLite Micro.
- Weights quantized per output channel, activations per tensor.
- Requantization by a 32-bit fixed-point multiplier and a shift, with
  round-half-away-from-zero, so the result does not depend on the compiler.
- ReLU6 after every convolution: bounded activations make the range checks
  in section 8 tight.
- The input is normalized in integers: the window's mean is subtracted
  and the result scaled to int8. The LED ring keeps lighting fixed between
  layers.
- A host reference in Python computes every layer in the same integers. The
  C kernels must match it bit for bit, since fault injection compares runs
  against a golden output and the FDIR re-runs an inference and compares.

## 7. Classical check

An independent verdict for every class, so that FDIR has two to compare:

| Class | Classical check |
|---|---|
| Layer shift | Register the part's outline against the outline expected from the G-code |
| Warping | Drift of corners and edges between layers, with the thermal camera's gradient across the part |
| Under- and over-extrusion | Variance and spectrum of the line texture against the expected line pitch |
| Stringing | Thin-line response in the gaps between separate islands of the layer |

## 8. Fault-tolerance hooks (RQ2)

Each hook is switched on and off on its own, as the hardware mechanisms are,
so each can be measured.

| Hook | What it does | Cost |
|---|---|---|
| Activation range check | Flags values outside bounds profiled on training data | A compare per output |
| Convolution checksum | Checks each layer's output sum against precomputed weight column sums (Hari et al.) | About 1/C_out extra work |
| Weight CRC | CRC of each layer's weights before use | About 12 KB read per inference |
| Re-run | On disagreement with the classical check, inference is run again (FDIR order) | A second inference |

## 9. Run time

Estimated at 5–8 cycles per MAC (not measured):

| Patches per layer | MACs | 40 MHz, 5 cycles | 40 MHz, 8 cycles |
|---|---|---|---|
| 9 | 6.3 M | 0.8 s | 1.3 s |
| 16 | 11.0 M | 1.4 s | 2.2 s |
| 20 (a full window) | 13.7 M | 1.7 s | 2.7 s |

A full window fits the 3 s budget at the faster estimate. At the slower one,
only about 0.3 s is left for the capture and the classical check, so the
patch cap per layer (at most 20) is set once the kernels are measured (open
item 2). The kernels are written in C
first; a DSP accelerator is considered only if measurement misses the budget.

## 10. Training

1. Images from our printer, labelled automatically by deliberately offsetting
   print parameters (flow, speed, temperature, Z offset), as in CAXTON (Brion
   and Pattinson, 2022). Layer shift and warping are provoked mechanically.
2. A pretrained teacher (MobileNetV2 class) fine-tuned on those images, which
   is the transfer learning the proposal names; CAXTON's public data can be
   used to pre-train it.
3. The two networks above trained from the teacher by distillation, then
   with quantization in the loop, and checked per class against the 90 %
   target.

## 11. Open items

1. Windowed capture: try the OV7670 window registers, and agree the camera's
   mount and field of view with the Printer team (target about 4 px/mm).
   Owner: Chip, Printer.
2. Measure cycles per MAC of the C kernels on the core, in C3 at 40 MHz and
   C4 at 35 MHz, and fix the patch count. Owner: Firmware.
3. Write the host reference and the C kernels, and check them bit for bit.
   Owner: Firmware.
4. Collect and label the first images. Owner: Printer, Lead.
5. Fault-injection workload: a full inference is tens of millions of cycles,
   long for Verilator campaigns of 300 runs per target. Decide between a
   reduced workload (one patch) and injection per layer. Owner: Lead.
6. Patch count in C4 at 35 MHz. With 20 patches a layer takes 1.95 s at
   5 cycles per MAC and 3.12 s at 8, over the 3 s budget. The limit is about
   7.7 cycles per MAC. If item 2 measures more than that, either cap C4 at
   19 patches (2.97 s at 8 cycles) or allow C4 about 3.2 s per layer.
   Decide after item 2. Owner: Lead, Firmware.

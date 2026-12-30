# Layer-inspection model

**Status:** draft architecture, 23 Dec 2026; kernels and run time measured
25 Dec 2026. Owner: Lead and Firmware. Reviewers: Chip, Printer. Nothing is
trained yet: the networks run with random weights of the final shapes. Sizes
and operation counts are computed from the layer shapes
(`util/net_budget.py`); run times are measured in simulation (section 9).
Change this file through a pull request.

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
| 25 Dec 2026 | At most 11 patches per layer at 40 MHz (9 in C4 at 35 MHz), chosen by `inspect_select()`. | Measured at 13.7 cycles per MAC, a full window of 20 patches takes 4.7 s. The cap meets the budget in software, with no hardware change, and covers a full window in two layers (three in C4). |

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

Runs on 64×64 patches at full resolution, read from the frame buffer and
normalized (section 6) into the smaller activation buffer as the first step. Patches tile the capture window without
overlap (stride 64): 5 × 4 = 20 patches for a full 320×240 window, the last
row placed at the bottom edge. Only patches that the layer's G-code covers
are run, so a small or sparse layer costs less, and at most 11 per layer (9
in C4; section 9). When more are covered, `inspect_select()` runs first the
patches that flagged a defect on the previous layer, then the others in
turn, so a full window is covered every two layers (three in C4). An overlapping tiling (stride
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
- Implemented: the reference is `util/inspect_ref.py`, the kernels are
  `sw/c/inspect/`. `inspect_ref.py gen` writes the model and golden headers
  (`inspect_model.h`, `inspect_golden.h`); `inspect_ref.py check` compiles
  the kernels on the host and compares every layer's output and the verdict
  with the reference over random models, frames, patch masks and hook flags.
  CI runs the check and fails if the committed headers differ from the
  generated ones.
- Layouts: activations HWC; convolution weights `[cout][3][3][cin]`,
  depthwise `[3][3][c]`, pointwise `[cout][cin]`. Padding as TensorFlow
  `SAME`. Requantization `acc·m / 2^(31+shift)` per output channel; global
  average pool rounds to nearest; the fully connected layer gives int32
  logits.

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

The first three are implemented in `sw/c/inspect/` and selected per call by
`INSPECT_F_RANGE`, `INSPECT_F_CSUM` and `INSPECT_F_CRC`. With all three on,
a patch costs 16.5 % more cycles (section 9). The checksum covers the
pointwise layers, which hold most of the MACs.

Software fault injection (`util/inspect_fi.py`, 1,000 single bit flips per
kind, one full window, random weights) gives:

| Fault | Hooks off: masked / logits changed / verdict wrong | Hooks on: detected / verdict wrong |
|---|---|---|
| Weight, bias, multiplier or shift bit (persistent) | 251 / 721 / 28 | 1,000 / 0 |
| Activation byte after requantization | 239 / 761 / 0 | 0 / 0 |
| Accumulator (int32) | 569 / 431 / 0 | 695 / 0 |

- The weight CRC catches every weight fault. Most of the 28 wrong verdicts
  were bias and shift bits.
- No hook sees a stored activation that is flipped: it stays in range, and
  the checksum is computed from the input as the layer reads it. Activations
  live in the data RAM, so in C1–C4 its ECC covers them; in C0 nothing does.
- Repeated on a trained model (`inspect_fi.py --model --frame`, 300 flips
  per kind on each of two frames, a good layer and a stringing layer; the
  model was trained by `inspect_train.py` on synthetic images, so the
  counts show that the tooling works on trained weights, not the flight
  model's rates):

  | Fault | Hooks off, verdict wrong: good / stringing frame | Hooks on, detected: good / stringing |
  |---|---|---|
  | Weight, bias, multiplier or shift bit | 3 / 2 | 300 / 300 |
  | Activation byte | 0 / 1 | 0 / 0 |
  | Accumulator | 0 / 0 | 217 / 218 |

  The pattern is the random model's: the weight CRC catches every weight
  fault, and a flipped stored activation gets through, for the data RAM's
  ECC to cover.
- Wrong-verdict counts are not representative yet: with random weights the
  global network decides most verdicts. They are repeated with the trained
  model. The same workload is used in the RTL campaigns
  (`sw/c/tests/fi_inspect`, one patch and the global network, built with and
  without the hooks).

## 9. Run time

Measured on C0 in Verilator (`sw/c/tests/inspect_bench`,
`util/run_inspect_bench.sh`), `-O2`, weights and code in the instruction
RAM. The kernels work on 32-bit words: four channels at a time in the
depthwise layers, four outputs by four inputs per load in the pointwise
layers.

| Run | C0 cycles | C0 cycles per MAC | C1 and C4 cycles | C1 and C4 cycles per MAC |
|---|---|---|---|---|
| One patch | 9.15 M | 13.6 | 9.16 M | 13.7 |
| One patch, all hooks on | 10.66 M | 15.9 | 10.67 M | 15.9 |
| Global network | 4.38 M | 17.8 | 4.46 M | 18.1 |
| Full window (20 patches and the global network) | 187.5 M | 13.7 | 187.7 M | 13.7 |

The data RAM's ECC in C1 costs 0.1 % on a patch and 1.8 % on the global
network. Under ECC every byte store is a read-modify-write that can stall
the next access; the global network stores more bytes per MAC. With 11
patches a layer takes 105.2 M cycles in C1, 2.63 s at 40 MHz. C4 takes
the same cycles as C1, to the cycle: the vote adds no stalls. With 9
patches a layer takes 86.9 M cycles in C4, 2.48 s at 35 MHz.

The earlier estimate of 5–8 cycles per MAC was optimistic. About 5
instructions go to each MAC (loads, unpacking bytes, multiply, add), and the
`RV32MFast` multiplier takes 3–4 cycles.

| Patches per layer | 40 MHz | 35 MHz (C4) |
|---|---|---|
| 9 | 2.17 s | 2.48 s |
| 11 | 2.63 s | 3.00 s |
| 20 (a full window) | 4.69 s | 5.36 s |

With about 0.3 s kept for the capture and the classical check, the 3 s budget
allows 11 patches per layer at 40 MHz and 9 in C4, with the hooks off; with
them on, 9 and 8. A full window misses the budget by about 1.7 s at 40 MHz,
so the patches are capped (decision of 25 Dec 2026): 11 per layer at 40 MHz
and 9 in C4 (`INSPECT_MAX_PATCHES`, set from the build's clock). A firmware
build that runs the hooks on every layer lowers the cap to 9 and 8.

The longest single layer (the second patch layer, 131,072 MACs in the
pointwise part) takes about 45 ms at 40 MHz and 51 ms at 35 MHz at the
average cost per MAC. `inspect_run` calls `inspect_yield()` after every
layer, where the firmware kicks the watchdog, so the chunks stay near the
50 ms limit; in C4 that layer is to be split in two.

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

### 10.1 Pipeline

`util/inspect_train.py` (PyTorch, CPU is enough) does step 3's training
and the conversion to the firmware's integers. It does not yet distil from
a teacher: it trains the two networks directly on the labels.

```bash
python util/inspect_train.py train --data DIR --out model.npz
python util/inspect_ref.py check --model model.npz      # C kernels against it, bit for bit
python util/inspect_ref.py gen --model model.npz        # writes sw/c/inspect/inspect_*.h
```

- **Data:** a directory with `labels.csv` (image, label, and optionally
  which of the 20 patches show the defect) and the images. Each image is
  converted to greyscale and framed to 320×240 as the capture window
  would frame it. Network inputs are computed by the same integer code as
  the firmware (`inspect_ref.patch_input` and `global_input`), so training
  sees exactly what the chip sees. Validation is split by image, per class.
- **Training:** float training with batch normalization, then the batch
  normalization folded into the convolutions, then quantization-aware
  fine-tuning that rounds weights (per output channel) and activations (per
  tensor, ReLU6 on 0–127) to the export's own scales. Augmentation: flips
  and contrast, on the integer inputs.
- **Export:** int8 weights in the kernels' layouts, int32 biases,
  requantization multipliers and shifts, range-check bounds profiled on the
  training inputs, and per-class verdict thresholds tuned on the validation
  images. The model is an `.npz` of plain arrays; the `.json` next to it has
  the confusion matrix and per-class accuracy, computed through the
  firmware's own verdict logic.
- **Checked on synthetic images** (`inspect_train.py synth`, 60 per class;
  they test the pipeline, not the model): the integer model agrees with the
  quantized float model on 100 % of validation patches and frames; the C
  kernels match it bit for bit with every hook combination; the exported
  model is 16.7 KB with the checksums, multipliers and shifts.

## 11. Open items

1. Windowed capture: try the OV7670 window registers, and agree the camera's
   mount and field of view with the Printer team (target about 4 px/mm).
   Owner: Chip, Printer.
2. Done 25 Dec 2026: run time measured at 13.7 cycles per MAC; the patches
   are capped at 11 per layer (9 in C4). C1 measured the same within 0.1 %
   per patch, and C4 the same as C1, so both caps hold. Kernel work on the
   pointwise loop would raise the cap; the single-cycle multiplier and an
   accelerator are not pursued for now. Owner: Firmware.
3. Done 25 Dec 2026: host reference and C kernels, bit-exact, checked in CI.
4. Collect and label the first images. Owner: Printer, Lead.
5. Done 25 Dec 2026: the RTL fault-injection workload is one patch and the
   global network (`sw/c/tests/fi_inspect`, about 13.5 M cycles); the full
   window is covered by the software injector (`util/inspect_fi.py`).
6. Done 25 Dec 2026: 9 patches per layer in C4 (item 2).

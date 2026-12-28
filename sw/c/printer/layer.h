// The layer change: park, capture, inspect, decide.
//
// While a layer prints, every extruding move is drawn into a map of the
// camera window (0.5 mm cells), and the path length is added up. When the
// next ;LAYER:n (or ;END) arrives, the head is lifted and parked clear of the
// camera, a frame is captured with the LED ring on, and the classical check
// compares it with the map:
//   - coverage: bead pixels on this layer's path, against the number the
//     path length should give (two pixels wide at 4 px/mm);
//   - stray: bright pixels away from every layer's path so far and from stray
//     material already found on earlier layers. If most of
//     them fit this layer's path moved by some offset, the layer has shifted.
//   - raised: the share of this layer's path that got brighter since the last
//     inspection (a taller stack is lit more), against cells away from the
//     path that did. A layer laid elsewhere, even on top of material already
//     there, leaves its own path as it was.
// Verdict: shift if under half the path rose while material rose elsewhere,
// or if stray pixels fit an offset; stringing if there are stray
// pixels that do not; under- or over-extrusion if coverage is below 70 % or
// above 150 %; good otherwise.
//
// Action: good continues; under- and over-extrusion change the flow by 10 %
// for the next layer; a shift re-homes X and Y; stringing has no correction
// and continues. A defect MAX_RETRIES layers in a row pauses the print with
// the head parked. Built with PRINTER_CLASSIFIER, the networks
// (sw/c/inspect) run on the same frame, and the firmware acts only when the
// two verdicts agree: on disagreement the networks run once more, and if the
// two still disagree the print pauses (doc/chip-printer-spec.md, section 5).
//
// Each inspection writes an L record: layer, classifier class, confidence,
// classical class, action, then the coverage (%), the stray pixel count and
// the raised share of the path (%).
#ifndef PRINTER_LAYER_H_
#define PRINTER_LAYER_H_

#include <stdint.h>

void layer_init(void);

// An extruding move from (x0, y0) to (x1, y1), machine micrometres.
void layer_note(int32_t x0, int32_t y0, int32_t x1, int32_t y1);

// A layer comment: inspects the layer that just ended (if it extruded
// anything). `last` for ;END.
void layer_change(int32_t next, int last);

// M24 after a pause: back over the part.
int layer_resume(void);

// Counts for the end-of-job summary.
uint32_t layer_inspected(void);
uint32_t layer_defects(void);
// The verdicts and actions of every check so far, folded into one word, for
// the fault campaign's result (no times or pixel counts in it).
uint32_t layer_verdicts(void);

#endif  // PRINTER_LAYER_H_

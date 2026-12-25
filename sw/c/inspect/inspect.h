// Layer-inspection networks (doc/model-architecture.md): integer kernels
// that match util/inspect_ref.py bit for bit.
//
// inspect_run() takes one 320x240 capture window, runs the patch network on
// the patches selected by a mask and the global network once, and returns
// every logit and the layer's verdict. Activations live in two static
// buffers in the data RAM (24 KiB); weights are constants in the
// instruction RAM (inspect_model.h, generated).
#ifndef INSPECT_H_
#define INSPECT_H_

#include <stdint.h>

#define INSPECT_WIN_W 320
#define INSPECT_WIN_H 240
#define INSPECT_PATCHES 20      // 5 x 4 patches of 64x64 at stride 64
#define INSPECT_PATCH_CLASSES 4  // good, stringing, over-, under-extrusion
#define INSPECT_GLOBAL_CLASSES 3  // good, warping, layer shift

// Patches run per layer, so a layer fits the 3 s budget (model doc, section
// 9): 11 at 40 MHz, 9 in C4 at 35 MHz.
#ifndef INSPECT_MAX_PATCHES
#if defined(SYSCLK_FREQ) && SYSCLK_FREQ < 40000000
#define INSPECT_MAX_PATCHES 9
#else
#define INSPECT_MAX_PATCHES 11
#endif
#endif

// Verdict classes, as in the L telemetry record.
enum {
  INSPECT_GOOD,
  INSPECT_STRINGING,
  INSPECT_OVER,
  INSPECT_UNDER,
  INSPECT_WARPING,
  INSPECT_SHIFT
};

// Fault-tolerance hooks, each switched on its own (section 8). They count
// what they find and never change the outputs.
#define INSPECT_F_CRC 1u    // CRC of each layer's weights before use
#define INSPECT_F_RANGE 2u  // accumulators against profiled bounds
#define INSPECT_F_CSUM 4u   // pointwise layers: output sum against column sums

enum { INSPECT_CONV, INSPECT_DW, INSPECT_PW };

typedef struct {
  uint8_t type, cin, cout, stride, amax;
  const int8_t *w;     // conv [cout][3][3][cin], dw [3][3][c], pw [cout][cin]
  const int32_t *b;    // bias per output channel
  const int32_t *m;    // requantization multiplier, in [2^30, 2^31)
  const uint8_t *sh;   // extra right shift: out = acc * m / 2^(31 + sh)
  const int32_t *cs;   // pw only: column sums of w, for the checksum
  int32_t lo, hi;      // accumulator bounds for the range check
  uint32_t crc;        // CRC-32 of w, b, m and sh, in that order
} inspect_layer_t;

typedef struct {
  int32_t mean;  // window mean, subtracted from every input pixel
  int32_t patch[INSPECT_PATCHES][INSPECT_PATCH_CLASSES];  // 0 if not run
  int32_t global[INSPECT_GLOBAL_CLASSES];
  uint8_t votes[INSPECT_PATCH_CLASSES];  // patches that voted for each class
  uint8_t verdict;  // INSPECT_GOOD ... INSPECT_SHIFT
  int32_t margin;   // logit margin of the deciding vote (0 for good)
  uint32_t crc_err, range_err, csum_err;
} inspect_result_t;

// Runs both networks on a window whose rows are `stride` bytes apart.
// `mask` bit i selects patch i (row-major, 5 per row). Returns the verdict.
int inspect_run(const uint8_t *win, int stride, uint32_t mask, uint32_t flags,
                inspect_result_t *r);

// Chooses at most `max` patches of `covered` (the patches the layer's G-code
// covers) for this layer: first those in `keep` (patches that flagged a
// defect on the previous layer), then the rest in turn, starting where the
// previous layer stopped. Every covered patch is run at least once in
// ceil(covered / max) layers. Returns the mask for inspect_run().
uint32_t inspect_select(uint32_t covered, uint32_t keep, uint32_t layer, int max);

// Called after every layer; firmware overrides it to kick the system
// watchdog and reach the triplicated core's resync point (default: nothing).
void inspect_yield(void);

#endif  // INSPECT_H_

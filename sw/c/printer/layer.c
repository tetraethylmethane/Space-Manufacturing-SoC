#include "layer.h"

#include "camera.h"
#include "config.h"
#include "demo_system.h"
#include "dev_access.h"
#include "fdir.h"
#include "planner.h"
#include "printer.h"
#include "pwm.h"
#include "telemetry.h"

#ifdef PRINTER_CLASSIFIER
#include "inspect.h"
#endif

// Classes, numbered as the networks' verdicts (inspect.h); the classical
// check never gives warping.
enum { CL_GOOD, CL_STRINGING, CL_OVER, CL_UNDER, CL_WARPING, CL_SHIFT };
static const char *const class_names[] = {"good", "stringing", "over", "under", "warping", "shift"};

#define CELL_UM 500                 // map cell: 2 x 2 pixels
#define MAP_W (CAM_W / 2)
#define MAP_H (CAM_H / 2)
#define BRIGHT 128                  // a bead pixel
#define PX_PER_MM_PATH (2 * CAM_PX_MM)  // a 0.4 mm bead is about 2 px wide
#define COVER_MIN 70                // percent
#define COVER_MAX 150
#define STRAY_KEEP 256              // stray pixels kept for the shift search
#define SHIFT_MAX 12                // cells (6 mm) searched each way
#define FLOW_STEP 10
#define FLOW_MIN 70
#define FLOW_MAX 130

static uint8_t cur[MAP_W * MAP_H / 8];  // this layer's path
static uint8_t cum[MAP_W * MAP_H / 8];  // every earlier layer's path
static uint8_t seen[MAP_W * MAP_H / 8]; // stray material found this time
static uint32_t path_um;                // this layer's extruded path length
static int32_t layer_no = -1;           // the layer being printed
static uint32_t inspected, defects;
static int in_a_row;                    // defective layers in a row
static int parked;
static uint16_t stray_x[STRAY_KEEP], stray_y[STRAY_KEEP];

static int map_get(const uint8_t *m, int x, int y) {
  if (x < 0 || y < 0 || x >= MAP_W || y >= MAP_H) return 0;
  int i = y * MAP_W + x;
  return (m[i >> 3] >> (i & 7)) & 1;
}

static void map_set(uint8_t *m, int x, int y) {
  if (x < 0 || y < 0 || x >= MAP_W || y >= MAP_H) return;
  int i = y * MAP_W + x;
  m[i >> 3] |= (uint8_t)(1u << (i & 7));
}

static int map_near(const uint8_t *m, int x, int y, int r) {
  for (int dy = -r; dy <= r; dy++) {
    for (int dx = -r; dx <= r; dx++) {
      if (map_get(m, x + dx, y + dy)) return 1;
    }
  }
  return 0;
}

void layer_init(void) {
  for (unsigned i = 0; i < sizeof cur; i++) cur[i] = cum[i] = seen[i] = 0;
  path_um = 0;
}

uint32_t layer_inspected(void) { return inspected; }
uint32_t layer_defects(void) { return defects; }

static int32_t iabs(int32_t v) { return v < 0 ? -v : v; }

void layer_note(int32_t x0, int32_t y0, int32_t x1, int32_t y1) {
  int32_t dx = x1 - x0, dy = y1 - y0;
  int32_t n = (iabs(dx) > iabs(dy) ? iabs(dx) : iabs(dy)) / 125 + 1;  // every 1/8 mm
  for (int32_t i = 0; i <= n; i++) {
    int32_t x = x0 + (int32_t)((int64_t)dx * i / n) - CAM_X0_UM;
    int32_t y = y0 + (int32_t)((int64_t)dy * i / n) - CAM_Y0_UM;
    if (x >= 0 && y >= 0) map_set(cur, x / CELL_UM, y / CELL_UM);
  }
  path_um += isqrt64((uint64_t)((int64_t)dx * dx + (int64_t)dy * dy));
}

// One frame with the LED ring on (a watchdog-gated channel, like the heaters).
static uint32_t capture(void) {
  set_pwm(PWM_FROM_ADDR_AND_INDEX(PWM_BASE, CH_LED), PWM_TOP, PWM_TOP + 1);
  DEV_WRITE(CAMERA_BASE + CAM_WIDTH, CAM_W);
  DEV_WRITE(CAMERA_BASE + CAM_HEIGHT, CAM_H);
  DEV_WRITE(CAMERA_BASE + CAM_CTRL, CAM_CTRL_CAPTURE);
  uint32_t st;
  do {
    service();
    st = DEV_READ(CAMERA_BASE + CAM_STATUS);
  } while (st & CAM_STATUS_BUSY);
  set_pwm(PWM_FROM_ADDR_AND_INDEX(PWM_BASE, CH_LED), PWM_TOP, 0);
  return st;
}

typedef struct {
  int cls;
  int32_t cover;  // percent
  int32_t stray;  // pixels
  int dx, dy;     // shift found, cells
} classical_t;

static void classical(classical_t *c) {
  const volatile uint32_t *fb = (const volatile uint32_t *)FBUF_BASE;
  int32_t on_path = 0, stray = 0, kept = 0;
  for (int y = 0; y < CAM_H; y++) {
    for (int xw = 0; xw < CAM_W / 4; xw++) {
      uint32_t w = fb[y * (CAM_W / 4) + xw];
      if (!(w & 0x80808080u)) continue;  // no pixel of the four >= 128
      for (int k = 0; k < 4; k++) {
        if (((w >> (8 * k)) & 0xFF) < BRIGHT) continue;
        int x = xw * 4 + k, cx = x / 2, cy = y / 2;
        if (map_near(cur, cx, cy, 1)) {
          on_path++;
        } else if (!map_near(cur, cx, cy, 2) && !map_near(cum, cx, cy, 2)) {
          stray++;
          map_set(seen, cx, cy);
          if (kept < STRAY_KEEP) {
            stray_x[kept] = (uint16_t)cx;
            stray_y[kept] = (uint16_t)cy;
            kept++;
          }
        }
      }
      service();  // bead pixels cost tens of cycles each
    }
    service();
  }
  int32_t expect = (int32_t)(path_um * PX_PER_MM_PATH / 1000);
  c->cover = expect ? on_path * 100 / expect : 0;
  c->stray = stray;
  c->dx = c->dy = 0;

  int32_t stray_max = expect / 20 > 8 ? expect / 20 : 8;
  if (stray > stray_max) {
    // Does the stray material fit this layer's path, moved?
    int32_t best = 0;
    for (int dy = -SHIFT_MAX; dy <= SHIFT_MAX; dy++) {
      for (int dx = -SHIFT_MAX; dx <= SHIFT_MAX; dx++) {
        if (!dx && !dy) continue;
        int32_t s = 0;
        for (int i = 0; i < kept; i++) s += map_get(cur, stray_x[i] - dx, stray_y[i] - dy);
        if (s > best) {
          best = s;
          c->dx = dx;
          c->dy = dy;
        }
        service();
      }
    }
    c->cls = best * 2 >= kept ? CL_SHIFT : CL_STRINGING;
  } else if (c->cover < COVER_MIN) {
    c->cls = CL_UNDER;
  } else if (c->cover > COVER_MAX) {
    c->cls = CL_OVER;
  } else {
    c->cls = CL_GOOD;
  }
}

#ifdef PRINTER_CLASSIFIER
// Inference yields after every network layer: keep the control loops going.
void inspect_yield(void) { service(); }

static uint32_t keep_mask;

static uint32_t covered_patches(void) {
  uint32_t m = 0;
  for (int y = 0; y < MAP_H; y++) {
    for (int x = 0; x < MAP_W; x++) {
      if (map_get(cur, x, y)) m |= 1u << ((y * 2 / 64) * 5 + (x * 2 / 64));
    }
  }
  return m;
}
#endif

// Inspects the layer that just ended and acts on the verdict.
static void inspect(void) {
  if (planner_park()) return;
  parked = 1;
  uint32_t st = capture();
  classical_t c;
  if (st != CAM_STATUS_DONE) {
    // No image: nothing to judge. Report it and carry on.
    c.cls = -1;
    c.cover = c.stray = 0;
  } else {
    classical(&c);
  }

  int cls = c.cls;
  const char *net_class = "-";
  int32_t confidence = -1;
#ifdef PRINTER_CLASSIFIER
  if (st == CAM_STATUS_DONE) {
    uint32_t mask = inspect_select(covered_patches(), keep_mask, (uint32_t)layer_no, INSPECT_MAX_PATCHES);
    inspect_result_t r;
    const uint32_t hooks = INSPECT_F_CRC | INSPECT_F_RANGE | INSPECT_F_CSUM;
    int v = inspect_run((const uint8_t *)FBUF_BASE, CAM_W, mask, hooks, &r);
    if (v != cls) v = inspect_run((const uint8_t *)FBUF_BASE, CAM_W, mask, hooks, &r);  // re-run
    net_class = class_names[v];
    confidence = r.margin;
    keep_mask = v != INSPECT_GOOD ? mask : 0;
    if (v != cls) cls = -2;  // still disagree
  }
#endif

  const char *action = "continue";
  inspected++;
  if (cls == -2) {
    action = "pause";
  } else if (cls > CL_GOOD) {
    defects++;
    if (++in_a_row > MAX_RETRIES) {
      action = "pause";
    } else if (cls == CL_UNDER || cls == CL_OVER) {
      int32_t f = planner_flow() + (cls == CL_UNDER ? FLOW_STEP : -FLOW_STEP);
      if (f > FLOW_MAX) f = FLOW_MAX;
      if (f < FLOW_MIN) f = FLOW_MIN;
      planner_set_flow(f);
      action = cls == CL_UNDER ? "flow+10" : "flow-10";
    } else if (cls == CL_SHIFT) {
      action = "rehome";
    }
  } else if (cls == CL_GOOD) {
    in_a_row = 0;
  }

  tel_begin('L');
  tel_int(layer_no);
  tel_str(net_class);
  if (confidence < 0) tel_str("-");
  else tel_int(confidence);
  tel_str(c.cls >= 0 ? class_names[c.cls] : "no_image");
  tel_str(action);
  tel_int(c.cover);
  tel_int(c.stray);
  tel_end();

  if (action[0] == 'p') {
    fdir_fault(cls == -2 ? FAULT_VERDICTS : FAULT_LAYER_DEFECT, cls == -2 ? layer_no : cls);
    return;  // stays parked
  }
  if (cls == CL_SHIFT && planner_home((1u << PL_X) | (1u << PL_Y))) return;
  if (planner_unpark()) return;
  parked = 0;
}

void layer_change(int32_t next, int last) {
  if (fdir_state != STATE_RUNNING) return;
  if (layer_no >= 0 && path_um) inspect();
  // What is on the bed now is known: stray material is judged once, on the
  // layer where it appeared, not again on every later layer.
  for (unsigned i = 0; i < sizeof cur; i++) {
    cum[i] |= cur[i] | seen[i];
    cur[i] = seen[i] = 0;
  }
  path_um = 0;
  layer_no = last ? -1 : next;
}

int layer_resume(void) {
  if (fdir_resume()) return -1;
  in_a_row = 0;
  if (parked && planner_unpark()) return -1;
  parked = 0;
  return 0;
}

#include "planner.h"

#include "config.h"
#include "dev_access.h"
#include "fdir.h"
#include "motion.h"
#include "printer.h"
#include "telemetry.h"
#include "thermal.h"

static int32_t pos_um[4];  // machine position of the last move's end
static int32_t steps[4];   // motor positions that go with it
static int32_t e_rem;      // E rounding carried between moves, steps x 1000
static int32_t flow = 100;
static int homed;
static uint32_t referenced;  // axes homed since reset, abort or M84 (bit per PL_ axis)
static int32_t park_from[3];

static const uint32_t es_cfg = MOTION_CONFIG_ENDSTOP_HIGH | MOTION_CONFIG_ENDSTOP_STOP;

static int32_t div_round(int64_t n, int32_t d) {
  return (int32_t)(n >= 0 ? (n + d / 2) / d : -((-n + d / 2) / d));
}

static int32_t iabs(int32_t v) { return v < 0 ? -v : v; }

uint32_t isqrt64(uint64_t v) {
  uint64_t r = 0, bit = 1ull << 62;
  while (bit > v) bit >>= 2;
  while (bit) {
    if (v >= r + bit) {
      v -= r + bit;
      r = (r >> 1) + bit;
    } else {
      r >>= 1;
    }
    bit >>= 2;
  }
  return (uint32_t)r;
}

void planner_init(void) {
  motion_run(0);
  motion_corexy(1);
  motion_config(AX_A, es_cfg);  // the X endstop's settings in CoreXY mode
  motion_config(AX_B, es_cfg);  // the Y endstop's
  motion_config(AX_Z, es_cfg);
  motion_config(AX_E, 0);
  for (int a = 0; a < MOTION_AXES; a++) {
    DEV_WRITE(MOTION_AXIS(a) + MOTION_STATUS, MOTION_STATUS_ENDSTOP | MOTION_STATUS_OVERFLOW);
  }
  DEV_WRITE(MOTION_ENABLE, 0);
}

int planner_homed(void) { return homed; }
int32_t planner_pos(int axis) { return pos_um[axis]; }
void planner_set_flow(int32_t pct) { flow = pct; }
int32_t planner_flow(void) { return flow; }

void planner_abort(void) {
  motion_abort();
  motion_run(0);
  DEV_WRITE(MOTION_ENABLE, 0);
  homed = 0;
  referenced = 0;
}

void planner_disable(void) {
  DEV_WRITE(MOTION_ENABLE, 0);
  homed = 0;
  referenced = 0;
}

void planner_set_pos(uint32_t mask, const int32_t pos[4]) {
  for (int a = 0; a < 4; a++) {
    if (mask & (1u << a)) pos_um[a] = pos[a];
  }
}

static int idle(void) {
  if (DEV_READ(MOTION_ACTIVE) != 0) return 0;
  for (int a = 0; a < MOTION_AXES; a++) {
    if (!(motion_status(a) & MOTION_STATUS_EMPTY)) return 0;
  }
  return 1;
}

// Starts the loaded segments together and waits for them, serviced.
static void run_and_wait(void) {
  motion_run(1);
  while (!idle()) service();
  motion_run(0);
}

static uint32_t endstop_flags(void) {
  uint32_t f = 0;
  for (int a = 0; a < 3; a++) {
    if (motion_status(a) & MOTION_STATUS_ENDSTOP) f |= 1u << a;
  }
  return f;
}

static void clear_endstop_flags(void) {
  for (int a = 0; a < 3; a++) DEV_WRITE(MOTION_AXIS(a) + MOTION_STATUS, MOTION_STATUS_ENDSTOP);
}

static void p_record(void) {
  tel_begin('P');
  for (int a = 0; a < 4; a++) tel_int(motion_position(a));
  tel_end();
}

// ------------------------------------------------------------- moves ---
//
// A move follows a trapezoid along its path: from START speed up to the feed
// at the move's acceleration, then down to START again at its end (there is
// no look-ahead, so every move starts and ends at that speed). The profile is
// cut into slices of SLICE_US; in each slice every axis takes the steps that
// bring it to its share of the path at the slice's end, evenly spaced, or a
// dwell if it has none. Each slice is one segment per axis, of the same
// length on every axis (the rounding of an interval is carried into the
// next slice), so the axes stay in step. The slices are queued while the
// move runs, a queue's depth ahead of the motors.

static uint32_t underruns;  // slices queued after an axis had run dry

uint32_t planner_underruns(void) { return underruns; }

typedef struct {
  int64_t len, v0, v, a;  // um, um/s, um/s, um/s^2
  int64_t ta, tc, t;      // us: accelerating, cruising, the whole move
  int64_t da;             // um covered while accelerating
} profile_t;

static void profile(profile_t *p) {
  if (p->v0 > p->v) p->v0 = p->v;
  p->da = (p->v * p->v - p->v0 * p->v0) / (2 * p->a);
  if (2 * p->da > p->len) {
    // Too short to reach the feed: a triangle.
    p->v = isqrt64((uint64_t)(p->v0 * p->v0 + p->a * p->len));
    if (p->v < p->v0) p->v = p->v0;
    p->da = p->len / 2;
  }
  p->ta = (p->v - p->v0) * 1000000 / p->a;
  p->tc = p->v ? (p->len - 2 * p->da) * 1000000 / p->v : 0;
  if (p->tc < 0) p->tc = 0;
  p->t = 2 * p->ta + p->tc;
  if (p->t < 1) p->t = 1;
}

// Distance along the path at time t (us).
static int64_t path_at(const profile_t *p, int64_t t) {
  int64_t s;
  if (t <= 0) return 0;
  if (t >= p->t) return p->len;
  if (t < p->ta) {
    s = p->v0 * t / 1000000 + p->a * t / 1000 * t / 2000000000;  // a t^2 / 2, um
  } else if (t < p->ta + p->tc) {
    s = p->da + p->v * (t - p->ta) / 1000000;
  } else {
    int64_t u = p->t - t;
    s = p->len - (p->v0 * u / 1000000 + p->a * u / 1000 * u / 2000000000);
  }
  return s < 0 ? 0 : s > p->len ? p->len : s;
}

static int queues_have_room(void) {
  for (int a = 0; a < MOTION_AXES; a++) {
    if (motion_status(a) & MOTION_STATUS_FULL) return 0;
  }
  return 1;
}

static int move_one(const int32_t t[4], int32_t feed) {
  int32_t dx = t[PL_X] - pos_um[PL_X], dy = t[PL_Y] - pos_um[PL_Y];
  int32_t dz = t[PL_Z] - pos_um[PL_Z], de = t[PL_E] - pos_um[PL_E];

  int32_t tgt[4];
  tgt[AX_A] = div_round((int64_t)(t[PL_X] + t[PL_Y]) * STEPS_MM_AB, 1000);
  tgt[AX_B] = div_round((int64_t)(t[PL_X] - t[PL_Y]) * STEPS_MM_AB, 1000);
  tgt[AX_Z] = div_round((int64_t)t[PL_Z] * STEPS_MM_Z, 1000);
  int64_t e_milli = (int64_t)de * STEPS_MM_E * flow / 100 + e_rem;  // steps x 1000
  int32_t de_steps = div_round(e_milli, 1000);
  e_rem = (int32_t)(e_milli - (int64_t)de_steps * 1000);
  tgt[AX_E] = steps[AX_E] + de_steps;

  int32_t d[4], nmax = 0;
  for (int a = 0; a < 4; a++) {
    d[a] = tgt[a] - steps[a];
    if (iabs(d[a]) > nmax) nmax = iabs(d[a]);
  }
  if (!nmax) {
    for (int a = 0; a < 4; a++) pos_um[a] = t[a];
    return PL_OK;
  }

  // Path length, top speed and acceleration within every axis's limits.
  profile_t p;
  p.len = isqrt64((uint64_t)((int64_t)dx * dx + (int64_t)dy * dy + (int64_t)dz * dz));
  if (!p.len) p.len = iabs(de);
  int xy = dx || dy;
  int64_t vmax = xy ? MAX_FEED_XY : dz ? MAX_FEED_Z : MAX_FEED_E;  // mm/min
  int64_t v = feed < vmax * 1000 ? feed : vmax * 1000;            // um/min
  v /= 60;                                                        // um/s
  if (v < 1000) v = 1000;
  p.a = (xy ? ACCEL_XY : dz ? ACCEL_Z : ACCEL_E) * 1000LL;
  p.v0 = START_SPEED * 1000LL;
  if (dz) {
    // Z is slow: scale the path's limits so Z stays within its own.
    int64_t vz = (int64_t)MAX_FEED_Z * 1000 / 60 * p.len / iabs(dz);
    int64_t az = (int64_t)ACCEL_Z * 1000 * p.len / iabs(dz);
    if (vz < v) v = vz;
    if (az < p.a) p.a = az;
  }
  // No motor above MAX_STEP_RATE, or starting above START_RATE.
  int64_t vr = (int64_t)MAX_STEP_RATE * p.len / nmax;
  int64_t v0r = (int64_t)START_RATE * p.len / nmax;
  if (vr < v) v = vr;
  if (v0r < p.v0) p.v0 = v0r;
  if (p.v0 < 1) p.v0 = 1;
  p.v = v;
  profile(&p);

  // Slices: SLICE_US each, the last one taking the remainder.
  int64_t slices = p.t / SLICE_US;
  if (slices < 1) slices = 1;
  int32_t done[4] = {0, 0, 0, 0};
  uint32_t carry[4] = {0, 0, 0, 0};
  int64_t t_prev = 0;
  int started = 0;
  for (int64_t k = 1; k <= slices; k++) {
    int64_t t_k = k == slices ? p.t : k * SLICE_US;
    int64_t s = path_at(&p, t_k);
    uint32_t clocks = (uint32_t)((t_k - t_prev) * (SYSCLK_FREQ / 1000000) / SIL_MOTION);
    t_prev = t_k;
    service();
    while (!queues_have_room()) {
      if (fdir_state == STATE_HALTED) return PL_ERR_STOPPED;
      service();
    }
    if (endstop_flags()) break;  // the hardware stopped an axis: see below
    for (int a = 0; a < 4; a++) {
      int32_t at = k == slices ? d[a] : (int32_t)((int64_t)d[a] * s / p.len);
      int32_t n = iabs(at - done[a]);
      done[a] = at;
      if (started && (motion_status(a) & MOTION_STATUS_EMPTY) && !(DEV_READ(MOTION_ACTIVE) & (1u << a))) {
        underruns++;
      }
      uint32_t c = clocks + carry[a];
      if (n) {
        uint32_t interval = c / (uint32_t)n;
        if (interval < MOTION_MIN_INTERVAL) interval = MOTION_MIN_INTERVAL;
        if (interval > 0xFFFFFF) interval = 0xFFFFFF;
        carry[a] = c - interval * (uint32_t)n;
        if (carry[a] > c) carry[a] = 0;
        motion_push(a, interval, 0, (uint16_t)n, d[a] > 0);
      } else {
        carry[a] = 0;
        // A dwell, with DIR 1: away from every endstop (DIR 0 moves towards
        // them). The motion block stops an axis whose endstop reads
        // triggered while a segment with the endstop's DIR is active, steps
        // or not, so a dwell with DIR 0 on Z, still on its endstop after G28,
        // halted the first move in X and Y alone.
        motion_push(a, c > 0xFFFFFF ? 0xFFFFFF : c < MOTION_MIN_INTERVAL ? MOTION_MIN_INTERVAL : c, 0, 0, 1);
      }
    }
    // Start once a few slices are queued on every axis, so all start together.
    if (!started && (k >= 4 || k == slices)) {
      motion_run(1);
      started = 1;
    }
  }
  if (!started) motion_run(1);
  while (!idle()) service();
  motion_run(0);
  if (fdir_state == STATE_HALTED) return PL_ERR_STOPPED;

  int bad = -1;
  for (int a = 0; a < 4; a++) {
    if (motion_position(a) != tgt[a]) bad = a;
  }
  if (bad >= 0 || endstop_flags()) {
    fdir_fault(FAULT_ENDSTOP, bad >= 0 ? bad : 0);
    return PL_ERR_STOPPED;
  }
  for (int a = 0; a < 4; a++) {
    steps[a] = tgt[a];
    pos_um[a] = t[a];
  }
  return PL_OK;
}

int planner_move(const int32_t t[4], int32_t feed) {
  if (fdir_state == STATE_HALTED) return PL_ERR_STOPPED;
  if (t[PL_X] < 0 || t[PL_X] > MAX_X_UM || t[PL_Y] < 0 || t[PL_Y] > MAX_Y_UM ||
      t[PL_Z] < 0 || t[PL_Z] > MAX_Z_UM) {
    return PL_ERR_LIMIT;
  }
  int xyz = t[PL_X] != pos_um[PL_X] || t[PL_Y] != pos_um[PL_Y] || t[PL_Z] != pos_um[PL_Z];
  if (xyz && !homed) return PL_ERR_HOMED;
  if (t[PL_E] != pos_um[PL_E] && thermal_temp(HEATER_HOT) < MIN_EXTRUDE_C * 10) return PL_ERR_COLD;
  DEV_WRITE(MOTION_ENABLE, 0xF);
  clear_endstop_flags();
  int r = move_one(t, feed);
  p_record();
  return r;
}

// The H record: where the endstop triggered on the slow approach, in the
// axis' steps and in um, in the coordinates the firmware held before this
// homing (doc/chip-printer-spec.md, section 6). After a homing the trigger
// point is 0, so on the next homing of the same axis the value is how far
// the axis had drifted from where the firmware thought it was: steps lost
// or gained, within the endstop's repeatability. The last field is 1 if the
// axis had been homed before (since reset, an abort or M84), 0 if the value
// means nothing.
static void h_record(int axis, int32_t trig, int32_t steps_mm) {
  static const char name[3][2] = {"X", "Y", "Z"};
  tel_begin('H');
  tel_str(name[axis]);
  tel_int(trig);
  tel_int(div_round((int64_t)trig * 1000, steps_mm));
  tel_int((referenced >> axis) & 1);
  tel_end();
  referenced |= 1u << axis;
}

// One homing approach of the motors in `ax` (bit per motor) by `dir`,
// `count` steps at `interval` clocks; non-zero if the endstop stopped it.
static int approach(uint32_t ax, const int dir[3], uint16_t count, uint32_t interval) {
  clear_endstop_flags();
  for (int a = 0; a < 3; a++) {
    if (ax & (1u << a)) motion_push(a, interval, 0, count, dir[a]);
  }
  run_and_wait();
  return fdir_state != STATE_HALTED && (endstop_flags() & ax) != 0;
}

// Home one axis: fast towards the endstop, back off, slowly in again.
// `ax` are the motors that move and `dir` their directions towards it.
static int home_axis(int axis, uint32_t ax, const int dir[3], int32_t travel_steps,
                     int32_t backoff_steps, uint32_t interval) {
  int away[3] = {!dir[0], !dir[1], !dir[2]};
  if (!approach(ax, dir, (uint16_t)travel_steps, interval)) {
    fdir_fault(FAULT_HOMING, axis);
    return PL_ERR_STOPPED;
  }
  for (int a = 0; a < 3; a++) {
    if (ax & (1u << a)) motion_push(a, interval, 0, (uint16_t)backoff_steps, away[a]);
  }
  run_and_wait();
  if (!approach(ax, dir, (uint16_t)(backoff_steps * 2), interval * 4)) {
    fdir_fault(FAULT_HOMING, axis);
    return PL_ERR_STOPPED;
  }
  clear_endstop_flags();
  return PL_OK;
}

int planner_home(uint32_t mask) {
  if (fdir_state == STATE_HALTED) return PL_ERR_STOPPED;
  DEV_WRITE(MOTION_ENABLE, 0xF);
  // DIR 0 moves towards every endstop. Homing speeds give the intervals.
  uint32_t iv_z = (uint32_t)((uint64_t)SYSCLK_FREQ * 60 / ((uint64_t)HOME_FEED_Z * STEPS_MM_Z) / SIL_MOTION);
  uint32_t iv_xy = (uint32_t)((uint64_t)SYSCLK_FREQ * 60 / ((uint64_t)HOME_FEED_XY * STEPS_MM_AB) / SIL_MOTION);
  int r = PL_OK;
  if (mask & (1u << PL_Z)) {
    static const int dz[3] = {0, 0, 0};
    r = home_axis(PL_Z, 1u << AX_Z, dz, (MAX_Z_UM + 5000) / 1000 * STEPS_MM_Z,
                  HOME_BACKOFF_UM * STEPS_MM_Z / 1000, iv_z);
    if (r) return r;
    h_record(PL_Z, motion_position(AX_Z), STEPS_MM_Z);
    pos_um[PL_Z] = 0;
    steps[AX_Z] = 0;
    motion_set_position(AX_Z, 0);
  }
  // X- is A- and B-; Y- is A- and B+. Both motors step together, so the
  // CoreXY endstop rule sees X (or Y) alone move.
  if (mask & (1u << PL_X)) {
    static const int dx[3] = {0, 0, 0};
    r = home_axis(PL_X, 3u, dx, (MAX_X_UM + 5000) / 1000 * STEPS_MM_AB,
                  HOME_BACKOFF_UM * STEPS_MM_AB / 1000, iv_xy);
    if (r) return r;
    // A = (X + Y) and B = (X - Y) in steps, so X is half of A + B.
    h_record(PL_X, div_round((int64_t)motion_position(AX_A) + motion_position(AX_B), 2), STEPS_MM_AB);
  }
  if (mask & (1u << PL_Y)) {
    static const int dy[3] = {0, 1, 0};
    r = home_axis(PL_Y, 3u, dy, (MAX_Y_UM + 5000) / 1000 * STEPS_MM_AB,
                  HOME_BACKOFF_UM * STEPS_MM_AB / 1000, iv_xy);
    if (r) return r;
    h_record(PL_Y, div_round((int64_t)motion_position(AX_A) - motion_position(AX_B), 2), STEPS_MM_AB);
  }
  if (mask & ((1u << PL_X) | (1u << PL_Y))) {
    // Both are referenced once both have been homed; homing one moves the
    // other's coordinate by nothing, as above.
    if (mask & (1u << PL_X)) pos_um[PL_X] = 0;
    if (mask & (1u << PL_Y)) pos_um[PL_Y] = 0;
    int32_t a = div_round((int64_t)(pos_um[PL_X] + pos_um[PL_Y]) * STEPS_MM_AB, 1000);
    int32_t b = div_round((int64_t)(pos_um[PL_X] - pos_um[PL_Y]) * STEPS_MM_AB, 1000);
    steps[AX_A] = a;
    steps[AX_B] = b;
    motion_set_position(AX_A, a);
    motion_set_position(AX_B, b);
  }
  if ((mask & 7u) == 7u) homed = 1;
  p_record();
  return PL_OK;
}

int planner_park(void) {
  park_from[0] = pos_um[PL_X];
  park_from[1] = pos_um[PL_Y];
  park_from[2] = pos_um[PL_Z];
  int32_t t[4] = {pos_um[PL_X], pos_um[PL_Y], pos_um[PL_Z] + PARK_LIFT_UM, pos_um[PL_E]};
  if (t[PL_Z] > MAX_Z_UM) t[PL_Z] = MAX_Z_UM;
  int r = planner_move(t, MAX_FEED_Z * 1000);
  if (r) return r;
  t[PL_X] = PARK_X_UM;
  t[PL_Y] = PARK_Y_UM;
  return planner_move(t, PARK_FEED * 1000);
}

int planner_unpark(void) {
  int32_t t[4] = {park_from[0], park_from[1], pos_um[PL_Z], pos_um[PL_E]};
  int r = planner_move(t, PARK_FEED * 1000);
  if (r) return r;
  t[PL_Z] = park_from[2];
  return planner_move(t, MAX_FEED_Z * 1000);
}

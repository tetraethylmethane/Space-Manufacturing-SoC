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
}

void planner_disable(void) {
  DEV_WRITE(MOTION_ENABLE, 0);
  homed = 0;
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

// Pushes `n` steps of axis `a` over `dur` clocks.
static void push(int a, int32_t n, uint32_t dur) {
  if (!n) return;
  uint32_t cnt = (uint32_t)iabs(n);
  uint32_t interval = dur / cnt;
  if (interval < MOTION_MIN_INTERVAL) interval = MOTION_MIN_INTERVAL;
  if (interval > 0xFFFFFF) interval = 0xFFFFFF;
  motion_push(a, interval, 0, (uint16_t)cnt, n > 0);
}

static int move_steps(const int32_t tgt_steps[4], uint32_t dur) {
  int32_t d[4];
  for (int a = 0; a < 4; a++) d[a] = tgt_steps[a] - steps[a];
  for (int a = 0; a < 4; a++) push(a, d[a], dur);
  run_and_wait();
  if (fdir_state == STATE_HALTED) return PL_ERR_STOPPED;
  int bad = -1;
  for (int a = 0; a < 4; a++) {
    if (motion_position(a) != tgt_steps[a]) bad = a;
  }
  if (bad >= 0) {
    fdir_fault(FAULT_ENDSTOP, bad);
    return PL_ERR_STOPPED;
  }
  for (int a = 0; a < 4; a++) steps[a] = tgt_steps[a];
  return PL_OK;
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

  // Length of the path, and the feed limits of the axes that move.
  uint32_t len = isqrt64((uint64_t)((int64_t)dx * dx + (int64_t)dy * dy + (int64_t)dz * dz));
  if (!len) len = (uint32_t)iabs(de);
  if (!len) return PL_OK;
  if ((dx || dy) && feed > MAX_FEED_XY * 1000) feed = MAX_FEED_XY * 1000;
  if (!dx && !dy && dz && feed > MAX_FEED_Z * 1000) feed = MAX_FEED_Z * 1000;
  if (!dx && !dy && !dz && feed > MAX_FEED_E * 1000) feed = MAX_FEED_E * 1000;
  if (feed < 1000) feed = 1000;
  // Z is slow: a move with Z in it takes at least |dz| at MAX_FEED_Z.
  uint64_t dur = (uint64_t)len * 60 * SYSCLK_FREQ / (uint64_t)feed;
  uint64_t dur_z = (uint64_t)iabs(dz) * 60 * SYSCLK_FREQ / ((uint64_t)MAX_FEED_Z * 1000);
  if (dur_z > dur) dur = dur_z;
  // No motor above MAX_STEP_RATE.
  int32_t nmax = 0;
  for (int a = 0; a < 4; a++) {
    int32_t n = iabs(tgt[a] - steps[a]);
    if (n > nmax) nmax = n;
  }
  uint64_t dur_rate = (uint64_t)nmax * (SYSCLK_FREQ / MAX_STEP_RATE);
  if (dur_rate > dur) dur = dur_rate;
  dur /= SIL_MOTION;
  if (dur > 0xFFFFFFFFull) dur = 0xFFFFFFFFull;

  int r = move_steps(tgt, (uint32_t)dur);
  if (r == PL_OK) {
    for (int a = 0; a < 4; a++) pos_um[a] = t[a];
  }
  return r;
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

  // A segment counts at most 65,535 steps: split longer moves.
  int32_t nmax = 0;
  int32_t span[4] = {iabs(t[PL_X] - pos_um[PL_X] + t[PL_Y] - pos_um[PL_Y]) * STEPS_MM_AB / 1000,
                     iabs(t[PL_X] - pos_um[PL_X] - t[PL_Y] + pos_um[PL_Y]) * STEPS_MM_AB / 1000,
                     iabs(t[PL_Z] - pos_um[PL_Z]) * STEPS_MM_Z / 1000,
                     iabs(t[PL_E] - pos_um[PL_E]) * STEPS_MM_E / 1000 * 2};
  for (int a = 0; a < 4; a++) {
    if (span[a] > nmax) nmax = span[a];
  }
  int pieces = nmax / 60000 + 1;
  int32_t from[4];
  for (int a = 0; a < 4; a++) from[a] = pos_um[a];
  int r = PL_OK;
  for (int k = 1; k <= pieces && r == PL_OK; k++) {
    int32_t mid[4];
    for (int a = 0; a < 4; a++) mid[a] = from[a] + (int32_t)((int64_t)(t[a] - from[a]) * k / pieces);
    r = move_one(mid, feed);
  }
  p_record();
  return r;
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
  }
  if (mask & (1u << PL_Y)) {
    static const int dy[3] = {0, 1, 0};
    r = home_axis(PL_Y, 3u, dy, (MAX_Y_UM + 5000) / 1000 * STEPS_MM_AB,
                  HOME_BACKOFF_UM * STEPS_MM_AB / 1000, iv_xy);
    if (r) return r;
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

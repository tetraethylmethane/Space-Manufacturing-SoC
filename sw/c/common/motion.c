#include "motion.h"

int motion_push(int axis, uint32_t interval, int16_t add, uint16_t count, int dir) {
  uint32_t base = MOTION_AXIS(axis);
  if (DEV_READ(base + MOTION_STATUS) & MOTION_STATUS_FULL) return -1;
  DEV_WRITE(base + MOTION_INTERVAL, interval);
  DEV_WRITE(base + MOTION_ADD, (uint16_t)add);
  DEV_WRITE(base + MOTION_PUSH, ((uint32_t)(dir != 0) << 31) | count);
  return 0;
}

void motion_run(int run) { DEV_WRITE(MOTION_CTRL, run ? MOTION_CTRL_RUN : 0); }

void motion_abort(void) {
  uint32_t run = DEV_READ(MOTION_CTRL) & MOTION_CTRL_RUN;
  DEV_WRITE(MOTION_CTRL, run | MOTION_CTRL_ABORT);
}

int motion_wait_idle(uint32_t timeout) {
  for (uint32_t n = 0; n < timeout; n++) {
    int busy = DEV_READ(MOTION_ACTIVE) != 0;
    for (int a = 0; a < MOTION_AXES && !busy; a++) {
      busy = !(motion_status(a) & MOTION_STATUS_EMPTY);
    }
    if (!busy) return 0;
  }
  return -1;
}

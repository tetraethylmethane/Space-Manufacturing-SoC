#ifndef MOTION_H__
#define MOTION_H__

#include <stdint.h>

#include "demo_system_regs.h"
#include "dev_access.h"

// Step/direction motion generator (doc/bus-and-memory-map.md). Axes 0-3 are
// X, Y, Z, E. Each axis runs a queue of segments: COUNT steps, the first one
// INTERVAL clocks after the segment starts, the interval changing by ADD
// after every step. COUNT = 0 is a dwell.
#define MOTION_AXES 4
#define MOTION_QUEUE_DEPTH 16
#define MOTION_MIN_INTERVAL 250

#define MOTION_AXIS(a) (MOTION_BASE + (a) * 0x20)
#define MOTION_INTERVAL 0x00
#define MOTION_ADD 0x04
#define MOTION_PUSH 0x08
#define MOTION_STATUS 0x0C
#define MOTION_POSITION 0x10
#define MOTION_CONFIG 0x14
#define MOTION_ENDSTOP 0x18
#define MOTION_CTRL (MOTION_BASE + 0x100)
#define MOTION_ACTIVE (MOTION_BASE + 0x104)
#define MOTION_ENABLE (MOTION_BASE + 0x108)
#define MOTION_MODE (MOTION_BASE + 0x10C)  // [0] CoreXY: axes 0, 1 are motors A, B

#define MOTION_STATUS_ACTIVE (1 << 0)
#define MOTION_STATUS_FULL (1 << 1)
#define MOTION_STATUS_EMPTY (1 << 2)
#define MOTION_STATUS_ENDSTOP (1 << 3)
#define MOTION_STATUS_OVERFLOW (1 << 4)

#define MOTION_CONFIG_INVERT_DIR (1 << 0)
#define MOTION_CONFIG_ENDSTOP_STOP (1 << 1)
#define MOTION_CONFIG_ENDSTOP_HIGH (1 << 2)
#define MOTION_CONFIG_ENDSTOP_DIR (1 << 3)  // DIR value that moves towards it

#define MOTION_CTRL_RUN (1 << 0)
#define MOTION_CTRL_ABORT (1 << 1)

// Queue one segment. Returns 0, or -1 if the queue is full (nothing queued).
int motion_push(int axis, uint32_t interval, int16_t add, uint16_t count, int dir);

// Start or hold all axes. Queue segments with RUN clear to start axes together.
void motion_run(int run);

// CoreXY mode: axes 0 and 1 are motors A and B (X = A + B, Y = A - B), and
// endstops 0 and 1 stop both of them as the X and Y endstops (rtl/system/motion.sv).
static inline void motion_corexy(int on) { DEV_WRITE(MOTION_MODE, on ? 1u : 0u); }

// Stop every axis at once and empty every queue. Positions are kept.
void motion_abort(void);

// Wait until no axis is moving and every queue is empty, or `timeout` polls.
// Returns 0, or -1 on timeout.
int motion_wait_idle(uint32_t timeout);

static inline int32_t motion_position(int axis) {
  return (int32_t)DEV_READ(MOTION_AXIS(axis) + MOTION_POSITION);
}

static inline void motion_set_position(int axis, int32_t pos) {
  DEV_WRITE(MOTION_AXIS(axis) + MOTION_POSITION, (uint32_t)pos);
}

static inline uint32_t motion_status(int axis) {
  return DEV_READ(MOTION_AXIS(axis) + MOTION_STATUS);
}

static inline void motion_config(int axis, uint32_t config) {
  DEV_WRITE(MOTION_AXIS(axis) + MOTION_CONFIG, config);
}

#endif  // MOTION_H__

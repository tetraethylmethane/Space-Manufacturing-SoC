// Motion: millimetres to motor steps through the CoreXY frame, soft limits,
// homing, and one straight move at a time.
//
// Each move runs a trapezoid along its path, accelerating from START_SPEED to
// the feed and back, queued in slices of SLICE_US that keep the axes in
// step (planner.c). There is no look-ahead: every move starts and ends at
// START_SPEED, and the planner waits for a move to end before the next. The motion block's endstop
// stop and CTRL.ABORT act in hardware whatever this code does.
#ifndef PRINTER_PLANNER_H_
#define PRINTER_PLANNER_H_

#include <stdint.h>

enum { PL_X, PL_Y, PL_Z, PL_E };

#define PL_OK 0
#define PL_ERR_LIMIT -1     // outside the build volume
#define PL_ERR_HOMED -2     // XYZ move before homing
#define PL_ERR_COLD -3      // extrusion below MIN_EXTRUDE_C
#define PL_ERR_STOPPED -4   // the move was cut short (endstop or abort)

void planner_init(void);

// Linear move to (x, y, z, e) in machine micrometres at `feed` (mm/min x
// 1000). Writes a P record when it ends.
int planner_move(const int32_t target[4], int32_t feed);

// Home the axes in `mask` (bits PL_X, PL_Y, PL_Z), Z first. Returns PL_OK
// or PL_ERR_STOPPED (and a homing fault) if an endstop did not trigger.
int planner_home(uint32_t mask);

// Current machine position, micrometres (E: of filament, before flow).
int32_t planner_pos(int axis);

// G92: set the current machine position of the axes in `mask` without moving.
void planner_set_pos(uint32_t mask, const int32_t pos[4]);

int planner_homed(void);

// Extrusion multiplier in percent (100 = as commanded).
void planner_set_flow(int32_t pct);
int32_t planner_flow(void);

// Lift Z and move the head clear of the camera; and back.
int planner_park(void);
int planner_unpark(void);

// Stops all motion now (CTRL.ABORT), disables the drivers and forgets the
// homing. Safe to call from anywhere.
void planner_abort(void);

// M84.
void planner_disable(void);

// Slices queued after an axis had already run out (should be 0).
uint32_t planner_underruns(void);

// Integer square root.
uint32_t isqrt64(uint64_t v);

#endif  // PRINTER_PLANNER_H_

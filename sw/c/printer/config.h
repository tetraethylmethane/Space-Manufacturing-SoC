// Printer firmware configuration: the machine's values, from
// doc/chip-printer-spec.md and data/printer_params.json, which
// util/check_printer_params.py checks this file against. Values marked
// (target) there are to be replaced by the measured ones from
// doc/printer-checklist.md.
#ifndef PRINTER_CONFIG_H_
#define PRINTER_CONFIG_H_

#include "demo_system.h"

// Simulation against the printer model (dv/verilator/printer_model.sv). The
// model's thermal time runs SIL_SPEEDUP times faster than the clock, so the
// heater PWM period, the control rates and every thermal time limit are
// divided by it. Moves run SIL_MOTION times faster, so a layer takes
// seconds of simulation, not minutes; the model's stall limit is raised by
// the same factor (+printer_motion_speedup).
#ifdef PRINTER_SIL
#define SIL_SPEEDUP 5000
#define SIL_MOTION 10
#else
#define SIL_SPEEDUP 1
#define SIL_MOTION 1
#endif

// Plant seconds as clock cycles.
#define PLANT_S(s) ((uint32_t)((uint64_t)(s) * SYSCLK_FREQ / SIL_SPEEDUP))

// ----------------------------------------------------------- mechanics ---
// CoreXY: motor A = X + Y, motor B = X - Y. Positions are kept in micrometres.
#define STEPS_MM_AB 80
#define STEPS_MM_Z 400
#define STEPS_MM_E 93
#define AX_A 0
#define AX_B 1
#define AX_Z 2
#define AX_E 3

#define MAX_X_UM 120000  // build volume (soft limits)
#define MAX_Y_UM 120000
#define MAX_Z_UM 100000

#define MAX_FEED_XY 6000   // mm/min, 100 mm/s
#define MAX_FEED_Z 600     // mm/min, 10 mm/s
#define MAX_FEED_E 1800    // mm/min, for moves of E alone
#define MAX_STEP_RATE 20000  // steps/s per motor, below the stall rate
// Acceleration (mm/s^2) and the speed every move starts and ends at (mm/s),
// which also keeps a motor's first steps below START_RATE (steps/s). The
// profile is queued in slices of SLICE_US.
#define ACCEL_XY 1000
#define ACCEL_Z 200
#define ACCEL_E 1000
#define START_SPEED 10
#define START_RATE 2000
#define SLICE_US 2000
#define HOME_FEED_XY 3000  // mm/min
#define HOME_FEED_Z 600
#define HOME_BACKOFF_UM 2000
#define MIN_EXTRUDE_C 170  // no extrusion below this hot-end temperature

// Park position for the layer camera: clear of the camera's view (a window
// of CAM_W_UM x CAM_H_UM from the bed origin) by more than the carriage's
// half-width.
#define PARK_X_UM 100000
#define PARK_Y_UM 60000
#define PARK_LIFT_UM 2000
#define PARK_FEED 6000

// -------------------------------------------------------------- heaters ---
#define CH_HOT 12
#define CH_BED 13
#define CH_CHAMBER 14
#define CH_LED 15
#define PWM_TOP 254  // the counter is 8 bits: full on is PWM_TOP + 1 = 255

// Heater PWM at 10 Hz on the board (spec 2.2). PRESCALE + 1 clock periods
// per count, 255 counts per period.
#define PWM_PRESCALE (SYSCLK_FREQ / 10 / 255 / SIL_SPEEDUP - 1)

#define MAX_HOT_C 260
#define MAX_BED_C 100
#define MAX_CHAMBER_C 70
#define BAND_C 3          // M109 / M190 wait: within this many degrees
#define SETTLE_S 10       // ... for this long (plant seconds)
#define OVERSHOOT_C 15    // above the set point by more: runaway
// Heating check: while the heater is far below its set point, the
// temperature must rise by RISE_C within each RISE_*_S window.
#define RISE_C 2
#define RISE_HOT_S 30
#define RISE_BED_S 120
#define RISE_CHAMBER_S 300
// Holding check: once at temperature, falling more than DROP_C below the
// set point for DROP_S is a fault (heater or sensor come loose).
#define DROP_C 15
#define DROP_S 30
// Lowering a set point: the controller's reference falls no faster than
// this, in hundredths of a degree per second. Set below the rate at which
// each heater cools by itself, the heater stays in control and the
// temperature does not dip below the new set point; in vacuum such a dip on
// the hot end weakened the bond between layers. Tune on the machine
// (checklist H9).
#define DOWN_HOT_CS 120
#define DOWN_BED_CS 10
#define DOWN_CHAMBER_CS 1

// -------------------------------------------------------------- camera ---
#define CAM_W 320
#define CAM_H 240
#define CAM_PX_MM 4
#define CAM_X0_UM 0  // the window's corner on the bed (calibration, V1-V5)
#define CAM_Y0_UM 0
#define CAM_W_UM (CAM_W * 1000 / CAM_PX_MM)
#define CAM_H_UM (CAM_H * 1000 / CAM_PX_MM)

// ---------------------------------------------------------------- FDIR ---
#define MAX_RETRIES 3  // corrections in a row before the print pauses

// ----------------------------------------------------------- telemetry ---
// T and E records, in plant seconds: 1 Hz on the board (spec 6). In
// simulation a layer is minutes of plant time, so they are thinned out.
#ifdef PRINTER_SIL
#define TELEM_PERIOD_S 20
#else
#define TELEM_PERIOD_S 1
#endif

#endif  // PRINTER_CONFIG_H_

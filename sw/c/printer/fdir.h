// Fault detection, isolation and recovery for the printer firmware.
//
// Two kinds of fault:
//   - Safety faults (heaters, sensors, interlocks, motion): every heater off,
//     all motion aborted, drivers disabled; the printer is HALTED and answers
//     every line with an error until it is reset.
//   - Print faults (a layer that stays defective after MAX_RETRIES
//     corrections, or the two inspection verdicts disagreeing): motion stops
//     with the head parked and the heaters held; the printer is PAUSED until
//     the host sends M24 (resume) or M112 (stop).
// Each fault is reported once, as an F record: F,<ms>,<code>,<name>,<detail>.
#ifndef PRINTER_FDIR_H_
#define PRINTER_FDIR_H_

#include <stdint.h>

enum {
  FAULT_NONE,
  // Safety faults.
  FAULT_TC_OPEN,         // a thermocouple reports open (detail: which)
  FAULT_TC_DISAGREE,     // the two disagree by over 10 C (detail: 0.1 C)
  FAULT_TC_SPI,          // SPI transfer to a thermocouple failed
  FAULT_NTC_RANGE,       // bed or chamber thermistor open or short (detail: heater)
  FAULT_HEAT_STALLED,    // heating, but not rising (detail: heater)
  FAULT_TEMP_DROP,       // at temperature, then fell away (detail: heater)
  FAULT_OVER_TEMP,       // above the limit or the set point by too much (detail: heater)
  FAULT_INTERLOCK,       // the thermal interlock tripped (detail: its status)
  FAULT_HEATER_WDOG,     // the heater watchdog expired
  FAULT_HOMING,          // an endstop did not trigger while homing (detail: axis)
  FAULT_ENDSTOP,         // an endstop stopped a move that was not homing (detail: axis)
  FAULT_ESTOP,           // M112 from the host
  // Print faults.
  FAULT_LAYER_DEFECT,    // still defective after MAX_RETRIES corrections (detail: class)
  FAULT_VERDICTS,        // classifier and classical check disagree (detail: layer)
  // Reported at start-up only.
  FAULT_RESET,           // the last reset's cause, if not power-on (detail: CAUSE)
  FAULT_CODES
};

enum { STATE_RUNNING, STATE_PAUSED, STATE_HALTED };

extern volatile int fdir_state;

// Reports and reacts to a fault (see above). A safety fault while halted is
// still reported if it is new; print faults while halted are ignored.
void fdir_fault(int code, int32_t detail);

const char *fdir_name(int code);

// Called from the M24 handler: back to running if paused.
int fdir_resume(void);

#endif  // PRINTER_FDIR_H_

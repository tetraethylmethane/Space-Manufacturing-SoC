#include "fdir.h"

#include "demo_system.h"

#include "planner.h"
#include "telemetry.h"
#include "thermal.h"

volatile int fdir_state = STATE_RUNNING;
static uint32_t reported;  // safety faults already reported, one bit each

static const char *const names[FAULT_CODES] = {
    "none",         "tc_open",      "tc_disagree", "tc_spi",     "ntc_range",
    "heat_stalled", "temp_drop",    "over_temp",   "interlock",  "heater_wdog",
    "homing",       "endstop",      "estop",       "layer_defect", "verdicts",
    "reset"};

const char *fdir_name(int code) { return code >= 0 && code < FAULT_CODES ? names[code] : "?"; }

static void record(int code, int32_t detail) {
#ifdef PRINTER_FI
  if (code != FAULT_RESET) {
    puts("FI: DETECT ");
    puts(fdir_name(code));
    putchar('\n');
  }
#endif
  tel_begin('F');
  tel_int(code);
  tel_str(fdir_name(code));
  tel_int(detail);
  tel_end();
}

void fdir_fault(int code, int32_t detail) {
  if (code == FAULT_RESET) {
    record(code, detail);
    return;
  }
  if (code < FAULT_LAYER_DEFECT) {
    // Safety: everything off first, then report.
    thermal_shutdown();
    planner_abort();
    fdir_state = STATE_HALTED;
    if (!(reported & (1u << code))) {
      reported |= 1u << code;
      record(code, detail);
    }
    return;
  }
  if (fdir_state != STATE_RUNNING) return;
  fdir_state = STATE_PAUSED;
  record(code, detail);
}

int fdir_resume(void) {
  if (fdir_state != STATE_PAUSED) return -1;
  fdir_state = STATE_RUNNING;
  return 0;
}

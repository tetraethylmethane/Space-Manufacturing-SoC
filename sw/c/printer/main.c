// Printer firmware: runs a print job from the host over the UART
// (doc/chip-printer-spec.md, section 4), with the control loops, protections
// and telemetry of sections 5 and 6, and the layer inspection of layer.h.
//
// Every line is answered with `ok` (with values for M105 and M114) or
// `error: <reason>` before the next is read. Telemetry records are lines of
// their own, starting with a tag and a comma.
//
// Built with PRINTER_SIL, it runs the job compiled in from
// jobs/sil_job.gcode instead, echoes each line as "> line", prints a summary
// and halts the simulator (util/run_printer_job.sh).
//
// Built with PRINTER_FI as well, it runs jobs/fi_job.gcode for the fault
// campaign (util/fault_campaign.py) and prints that script's FI lines: the
// reset cause, exceptions (then a reset), detections, and at the end a
// RESULT signature over what the print did (positions, verdicts, flow,
// state), with the error counters.
#include <stdint.h>

#include "config.h"
#include "demo_system.h"
#include "dev_access.h"
#include "fdir.h"
#include "gcode.h"
#include "layer.h"
#include "planner.h"
#include "printer.h"
#include "protect.h"
#include "telemetry.h"
#include "thermal.h"
#include "uart.h"

#ifdef PRINTER_SIL
#include "sil_job.h"
#endif

#ifdef PRINTER_FI
// The campaign's watchdog: ten times the longest wait between services.
#define WDT_TIMEOUT 400000

void fi_trap(void) __attribute__((interrupt));

void fi_trap(void) {
  puts("FI: TRAP ");
  puthex(get_mcause());
  putchar('\n');
  syswdt_reset(SYSWDT_BASE);
}

static uint32_t crc32(uint32_t crc, uint32_t w) {
  crc ^= w;
  for (int k = 0; k < 32; k++) crc = (crc >> 1) ^ (0xEDB88320u & -(crc & 1));
  return crc;
}

// The end of a campaign run, as fi_workload prints it.
static void fi_result(void) {
  uint32_t sig = 0xFFFFFFFFu;
  for (int a = 0; a < 4; a++) sig = crc32(sig, (uint32_t)planner_pos(a));
  sig = crc32(sig, (uint32_t)fdir_state);
  sig = crc32(sig, layer_inspected());
  sig = crc32(sig, layer_defects());
  sig = crc32(sig, layer_verdicts());
  sig = crc32(sig, (uint32_t)planner_flow());
  // A safe point: if a core was outvoted, reset now rather than at the
  // system watchdog's resync deadline.
  if (syswdt_resync_pending(SYSWDT_BASE)) {
    puts("FI: RESYNC\n");
    syswdt_reset(SYSWDT_BASE);
  }
  // Work done and decisions made, for the campaign's work-to-failure and
  // decision-error counts: layers inspected and the verdict bits.
  puts("FI: LAYERS ");
  puthex(layer_inspected());
  puts(" VERDICTS ");
  puthex(layer_verdicts());
  putchar('\n');
  puts("FI: RESULT ");
  puthex(sig);
  puts(" ALERTS ");
  puthex(errcnt_read(FDIR_BASE, ERRCNT_ALERT_MINOR));
  putchar(' ');
  puthex(errcnt_read(FDIR_BASE, ERRCNT_ALERT_MAJOR));
  putchar(' ');
  puthex(errcnt_read(FDIR_BASE, ERRCNT_ALERT_BUS));
  putchar(' ');
  puthex(errcnt_read(FDIR_BASE, ERRCNT_BUS_ERROR));
  for (int n = ERRCNT_ECC_CORRECTED; n <= ERRCNT_RELOAD; n++) {
    putchar(' ');
    puthex(errcnt_read(FDIR_BASE, n));
  }
  for (int n = ERRCNT_DRAM_CORRECTED; n <= ERRCNT_DRAM_UNCORRECTABLE; n++) {
    putchar(' ');
    puthex(errcnt_read(FDIR_BASE, n));
  }
  // Peripheral vote mismatches (C2 and up), last so older parsers still work.
  putchar(' ');
  puthex(errcnt_read(FDIR_BASE, ERRCNT_PERIPH_TMR));
  putchar('\n');
}
#else
#define WDT_TIMEOUT (2 * SYSCLK_FREQ)
#endif

#ifdef PRINTER_SIL
// The longest time between two calls, to show the watchdog margin.
static uint32_t last_service, longest_gap;
#endif

void service(void) {
#ifdef PRINTER_SIL
  uint32_t now = get_mcycle();
  if (last_service && now - last_service > longest_gap) longest_gap = now - last_service;
  last_service = now;
#endif
  thermal_service();
  syswdt_kick(SYSWDT_BASE);
}

// ---------------------------------------------------------- job source ---

static char line[GCODE_LINE_MAX + 1];

#ifdef PRINTER_SIL
static const char *job = sil_job;

// Next line of the compiled-in job; 0 at its end.
static const char *next_line(void) {
  if (!*job) return 0;
  int n = 0;
  while (*job && *job != '\n') {
    if (n < GCODE_LINE_MAX) line[n++] = *job;
    job++;
  }
  if (*job) job++;
  line[n] = 0;
  puts("> ");
  puts(line);
  putchar('\n');
  return line;
}
#else
// Next line from the host, serviced while it waits. A line longer than
// GCODE_LINE_MAX is cut short, which the parser then rejects or reads as
// far as it got; the host never sends one.
static const char *next_line(void) {
  int n = 0;
  for (;;) {
    int c = uart_in(DEFAULT_UART);
    if (c == UART_EOF) {
      service();
      continue;
    }
    if (c == '\n') break;
    if (n < GCODE_LINE_MAX) line[n++] = (char)c;
  }
  line[n] = 0;
  return line;
}
#endif

// ------------------------------------------------------------ commands ---

static int absolute = 1;
static int32_t feed = 1800 * 1000;  // mm/min x 1000
static int32_t offset[4];           // G92: logical = machine + offset

static void ok(void) { puts("ok\n"); }

static void error(const char *why) {
  puts("error: ");
  puts(why);
  putchar('\n');
}

static void planner_error(int r) {
  switch (r) {
    case PL_ERR_LIMIT: error("outside build volume"); break;
    case PL_ERR_HOMED: error("not homed"); break;
    case PL_ERR_COLD: error("cold extrusion"); break;
    default: error(fdir_state == STATE_HALTED ? "halted" : "stopped"); break;
  }
}

static const uint32_t axis_bits[4] = {GC_X, GC_Y, GC_Z, GC_E};

static int32_t value(const gcode_t *g, int a) {
  return a == 0 ? g->x : a == 1 ? g->y : a == 2 ? g->z : g->e;
}

static void cmd_move(const gcode_t *g) {
  if (g->bare) {
    error("missing number");
    return;
  }
  if (g->have & GC_F) {
    if (g->f <= 0) {
      error("bad feed");
      return;
    }
    feed = g->f;
  }
  int32_t from[4], t[4];
  for (int a = 0; a < 4; a++) {
    from[a] = planner_pos(a);
    t[a] = from[a];
    if (g->have & axis_bits[a]) {
      t[a] = absolute ? value(g, a) - offset[a] : from[a] + value(g, a);
    }
  }
  int r = planner_move(t, feed);
  if (r) {
    planner_error(r);
    return;
  }
  if (t[PL_E] > from[PL_E] && (t[PL_X] != from[PL_X] || t[PL_Y] != from[PL_Y])) {
    layer_note(from[PL_X], from[PL_Y], t[PL_X], t[PL_Y]);
  }
  ok();
}

static void cmd_home(const gcode_t *g) {
  uint32_t mask = 0;
  if (g->have & GC_X) mask |= 1u << PL_X;
  if (g->have & GC_Y) mask |= 1u << PL_Y;
  if (g->have & GC_Z) mask |= 1u << PL_Z;
  if (!mask) mask = 7;
  int r = planner_home(mask);
  if (r) {
    planner_error(r);
    return;
  }
  for (int a = 0; a < 3; a++) {
    if (mask & (1u << a)) offset[a] = 0;
  }
  ok();
}

static void cmd_set_pos(const gcode_t *g) {
  if (g->bare || !(g->have & (GC_X | GC_Y | GC_Z | GC_E))) {
    error("missing number");
    return;
  }
  for (int a = 0; a < 4; a++) {
    if (g->have & axis_bits[a]) offset[a] = value(g, a) - planner_pos(a);
  }
  ok();
}

static void cmd_temp(const gcode_t *g, int heater, int wait) {
  if (!(g->have & GC_S) || (g->bare & GC_S)) {
    error("missing S");
    return;
  }
  if (thermal_set(heater, g->s / 1000)) {
    error(fdir_state == STATE_HALTED ? "halted" : "above limit");
    return;
  }
  while (wait && !thermal_settled(heater) && fdir_state != STATE_HALTED) service();
  if (fdir_state == STATE_HALTED) {
    error("halted");
    return;
  }
  ok();
}

static void report_pos(void) {
  static const char names[4] = {'X', 'Y', 'Z', 'E'};
  puts("ok");
  for (int a = 0; a < 4; a++) {
    putchar(' ');
    putchar(names[a]);
    putchar(':');
    out_milli(planner_pos(a) + offset[a]);
  }
  putchar('\n');
}

static void report_temps(void) {
  static const char names[3] = {'T', 'B', 'C'};
  puts("ok");
  for (int h = 0; h < 3; h++) {
    putchar(' ');
    putchar(names[h]);
    putchar(':');
    out_tenths(thermal_temp(h));
    putchar('/');
    out_int(thermal_target(h));
  }
  putchar('\n');
}

static void handle(const char *text) {
  gcode_t g;
  gcode_parse(text, &g);
  if (g.kind == GC_ERROR) {
    error(g.error);
    return;
  }
  if (g.kind == GC_EMPTY) {
    ok();
    return;
  }
  // Reports and the stop work in every state; the rest only while running
  // (a paused print also takes set points and M24).
  if (g.kind == GC_M) {
    switch (g.code) {
      case 105: report_temps(); return;
      case 114: report_pos(); return;
      case 112:
        fdir_fault(FAULT_ESTOP, 0);
        ok();
        return;
      default: break;
    }
  }
  if (fdir_state == STATE_HALTED) {
    error("halted");
    return;
  }
  if (fdir_state == STATE_PAUSED) {
    int allowed = g.kind == GC_M && (g.code == 24 || g.code == 104 || g.code == 140 || g.code == 141);
    if (!allowed) {
      error("paused");
      return;
    }
  }
  if (g.kind == GC_LAYER || g.kind == GC_END) {
    layer_change(g.code, g.kind == GC_END);
    if (fdir_state == STATE_HALTED) error("halted");
    else ok();
    return;
  }
  if (g.kind == GC_G) {
    switch (g.code) {
      case 0:
      case 1: cmd_move(&g); return;
      case 28: cmd_home(&g); return;
      case 90: absolute = 1; ok(); return;
      case 91: absolute = 0; ok(); return;
      case 92: cmd_set_pos(&g); return;
      default: break;
    }
  } else {
    switch (g.code) {
      case 24:
        if (layer_resume()) error("not paused");
        else ok();
        return;
      case 84: planner_disable(); ok(); return;
      case 104: cmd_temp(&g, HEATER_HOT, 0); return;
      case 109: cmd_temp(&g, HEATER_HOT, 1); return;
      case 140: cmd_temp(&g, HEATER_BED, 0); return;
      case 190: cmd_temp(&g, HEATER_BED, 1); return;
      case 141: cmd_temp(&g, HEATER_CHAMBER, 0); return;
      default: break;
    }
  }
  error("unsupported");
}

int main(void) {
  // Start-up: report why the last reset happened (spec 5), then arm the
  // system watchdog (2 s; 400k cycles for the fault campaign).
  uint32_t cause = syswdt_cause(SYSWDT_BASE);
#ifdef PRINTER_FI
  if (cause != SYSWDT_CAUSE_NONE) {
    puts("FI: RESET ");
    puthex(cause);
    putchar('\n');
  }
  install_exception_handler(0, &fi_trap);
#endif
  syswdt_start(SYSWDT_BASE, WDT_TIMEOUT);  // ignored if already enabled
  syswdt_kick(SYSWDT_BASE);
  thermal_init();
  planner_init();
  layer_init();
  puts("start\n");
  if (cause != SYSWDT_CAUSE_NONE) {
    fdir_fault(FAULT_RESET, (int32_t)cause);
    syswdt_clear_cause(SYSWDT_BASE);
  }

  const char *l;
  while ((l = next_line()) != 0) {
    handle(l);
    service();
  }

#ifdef PRINTER_SIL
  static const char *const states[] = {"running", "paused", "halted"};
  puts("printer: job end, ");
  puts(states[fdir_state]);
  puts(", layers inspected ");
  out_int((int32_t)layer_inspected());
  puts(", defective ");
  out_int((int32_t)layer_defects());
  puts(", flow ");
  out_int(planner_flow());
  puts("%, longest wait between services ");
  out_int((int32_t)longest_gap);
  puts(" cycles, planner underruns ");
  out_int((int32_t)planner_underruns());
  puts("\n");
  thermal_shutdown();
  planner_disable();
#ifdef PRINTER_FI
  fi_result();
#endif
  sim_halt();
#endif
  return 0;
}

// Software-in-the-loop test against the printer plant model
// (dv/verilator/printer_model.sv, sim_printer target; util/run_printer_sil.sh).
//
// Everything goes through the pins, as on the board: it homes Z, X and Y with
// the hardware endstop stop (X and Y in the motion block's CoreXY mode), heats the hot
// end, bed and chamber under closed-loop control from the thermocouples and
// thermistors, holds them, then prints a short L-shaped move with extrusion,
// checks the positions, and captures the layer with the camera to check the
// bead is where it was printed. It ends with PRINTER_SIL: PASS or FAILED and
// halts the simulator; the model prints where the printer actually is.
//
// Thermal time in the model runs SIL_SPEEDUP times faster than real time, so
// the heater PWM period and the control intervals here are divided by it.
//
// CoreXY: X and Y each move both motors (A = X + Y, B = X - Y), so the X and
// Y endstops stop both A and B, which the motion block does in CoreXY mode.
// The stop comes on the first step past the trigger point, so X and Y home
// one step (0.0125 mm) beyond it.
#include <stdint.h>

#include "camera.h"
#include "demo_system.h"
#include "dev_access.h"
#include "motion.h"
#include "protect.h"
#include "pwm.h"
#include "spi.h"
#include "watchdog.h"
#include "xadc.h"

#ifndef SIL_SPEEDUP
#define SIL_SPEEDUP 5000
#endif

// Real-time rates from doc/chip-printer-spec.md, section 2.2, scaled.
#define HOT_TICK (SYSCLK_FREQ / 4 / SIL_SPEEDUP)  // hot end PID at 4 Hz
#define BED_TICK (SYSCLK_FREQ / SIL_SPEEDUP)      // bed and chamber at 1 Hz
#define PWM_PRESCALE 3                            // 1,020 clocks per PWM period
#define PWM_TOP 254  // the counter is 8 bits: full on is PWM_TOP + 1 = 255

#define CH_HOT 12
#define CH_BED 13
#define CH_CHAMBER 14

// Set points for this test (C). The chamber is kept low to keep the run short.
#define SET_HOT 200
#define SET_BED 60
#define SET_CHAMBER 35
#define BAND 3          // "at temperature" means within this many degrees
#define HOLD_TICKS 30   // bed ticks (plant seconds) in band before printing
#define HEAT_TIMEOUT 900

// Mechanics (spec section 2.1, targets).
#define STEPS_MM_AB 80
#define STEPS_MM_Z 400
#define AX_A 0
#define AX_B 1
#define AX_Z 2
#define AX_E 3
#define HOME_INTERVAL 12500  // 4,000 steps/s: 50 mm/s in X or Y, 10 mm/s in Z

static int failures;

static void putdec(int32_t v) {
  char buf[12];
  int n = 0;
  uint32_t u = v < 0 ? (uint32_t)(-v) : (uint32_t)v;
  if (v < 0) putchar('-');
  do {
    buf[n++] = (char)('0' + u % 10);
    u /= 10;
  } while (u);
  while (n) putchar(buf[--n]);
}

static void fail(const char *what, int32_t got, int32_t want) {
  puts("FAIL ");
  puts(what);
  puts(": got ");
  putdec(got);
  puts(", want ");
  putdec(want);
  putchar('\n');
  failures++;
}

// ------------------------------------------------------------- sensors ---

static spi_t spi;

// One MAX6675 word. Returns the temperature in quarter degrees, or -1 for an
// open thermocouple, -2 if the SPI transfer failed.
static int32_t tc_read(int cs) {
  spi_select(&spi, cs);
  int hi = spi_xfer_byte(&spi, 0, 10000);
  int lo = spi_xfer_byte(&spi, 0, 10000);
  spi_select(&spi, -1);
  if (hi < 0 || lo < 0) return -2;
  uint32_t w = ((uint32_t)hi << 8) | (uint32_t)lo;
  if (w & 0x4) return -1;
  return (int32_t)((w >> 3) & 0xFFF);
}

// Thermistor codes every 5 C from 0 to 150 C (100 k, B 3950, 4.7 k divider
// from 1.0 V), the same curve as the model.
static const uint16_t ntc_table[31] = {
    4039, 4023, 4002, 3977, 3947, 3912, 3869, 3820, 3762, 3696, 3621,
    3537, 3444, 3342, 3232, 3114, 2989, 2859, 2724, 2586, 2447, 2307,
    2169, 2033, 1901, 1773, 1650, 1533, 1423, 1319, 1221};

// Temperature in tenths of a degree from an XADC code, or -1 outside the table.
static int32_t ntc_decic(uint32_t code) {
  if (code > ntc_table[0] || code < ntc_table[30]) return -1;
  int i = 0;
  while (code < ntc_table[i + 1]) i++;
  int32_t span = ntc_table[i] - ntc_table[i + 1];
  return i * 50 + (int32_t)(ntc_table[i] - code) * 50 / span;
}

// -------------------------------------------------------------- heaters ---

typedef struct {
  int ch;
  int32_t set_dc;   // set point, tenths of a degree
  int32_t kp;       // duty (1/256) per degree
  int32_t integ;    // integral, duty / 16
  int32_t temp_dc;  // last reading
} heater_t;

static heater_t hot = {CH_HOT, SET_HOT * 10, 8, 0, 0};
static heater_t bed = {CH_BED, SET_BED * 10, 16, 0, 0};
static heater_t chamber = {CH_CHAMBER, SET_CHAMBER * 10, 16, 0, 0};
static int sensor_fault;

static void heater_set(int ch, int32_t duty) {
  if (duty < 0) duty = 0;
  if (duty > PWM_TOP + 1) duty = PWM_TOP + 1;
  set_pwm(PWM_FROM_ADDR_AND_INDEX(PWM_BASE, ch), PWM_TOP, (uint32_t)duty);
}

// PI control. The integral runs only while the output is not saturated
// (anti-windup), so it neither winds up during a heat-up nor stops short of
// the set point when proportional action alone would settle off it.
static void heater_step(heater_t *h, int32_t temp_dc) {
  h->temp_dc = temp_dc;
  int32_t e = (h->set_dc - temp_dc) / 10;
  int32_t u = h->kp * e + h->integ / 16;
  if (u > 0 && u < PWM_TOP + 1) {
    h->integ += e;
    if (h->integ < 0) h->integ = 0;
    if (h->integ > 16 * (PWM_TOP + 1)) h->integ = 16 * (PWM_TOP + 1);
    u = h->kp * e + h->integ / 16;
  }
  heater_set(h->ch, u);
}

static void heaters_off(void) {
  heater_set(CH_HOT, 0);
  heater_set(CH_BED, 0);
  heater_set(CH_CHAMBER, 0);
}

static uint32_t next_hot, next_bed;
static uint32_t bed_ticks;
static int32_t tc_max_diff;

// Called from every wait loop: kicks the heater watchdog and runs the control
// loops when they are due.
static void service(void) {
  wdog_kick(WDOG_BASE);
  uint32_t now = get_mcycle();
  if ((int32_t)(now - next_hot) >= 0) {
    int32_t t0 = tc_read(0), t1 = tc_read(1);
    // A MAX6675 read during a conversion (up to 0.22 s) restarts it and
    // returns the old value, so a read that comes even slightly early keeps
    // getting stale data. The next read is timed from the end of this one,
    // not on a fixed schedule, so a whole conversion always fits between.
    next_hot = get_mcycle() + HOT_TICK;
    if (t0 < 0 || t1 < 0) {
      if (!sensor_fault) fail("thermocouple", t0 < 0 ? t0 : t1, 0);
      sensor_fault = 1;
    } else {
      int32_t d = t0 > t1 ? t0 - t1 : t1 - t0;
      if (d > tc_max_diff) tc_max_diff = d;
      if (d > 40 && !sensor_fault) {  // 10 C
        fail("thermocouples disagree (quarter C)", d, 40);
        sensor_fault = 1;
      }
      heater_step(&hot, (t0 + t1) * 10 / 8);
    }
  }
  if ((int32_t)(now - next_bed) >= 0) {
    next_bed += BED_TICK;
    bed_ticks++;
    int32_t tb = ntc_decic(xadc_code(XADC_BASE, XADC_VAUX(0)));
    int32_t tc = ntc_decic(xadc_code(XADC_BASE, XADC_VAUX(8)));
    if (tb < 0 || tc < 0) {
      if (!sensor_fault) fail("thermistor", tb < 0 ? tb : tc, 0);
      sensor_fault = 1;
    } else {
      heater_step(&bed, tb);
      heater_step(&chamber, tc);
    }
  }
  if (sensor_fault) heaters_off();
}

static int in_band(const heater_t *h) {
  int32_t d = h->temp_dc - h->set_dc;
  return d <= BAND * 10 && d >= -BAND * 10;
}

// --------------------------------------------------------------- motion ---

static void wait_idle_serviced(void) {
  while (DEV_READ(MOTION_ACTIVE) != 0) service();
  for (int a = 0; a < MOTION_AXES; a++) {
    while (!(motion_status(a) & MOTION_STATUS_EMPTY)) service();
  }
}

// Home X or Y: both motors towards the endstop, loaded with RUN clear so they
// start together; the motion block stops both when it triggers. `flag_axis`
// is the axis whose endstop it is (0 for X, 1 for Y).
static void home_xy(int flag_axis, int dir_a, int dir_b, const char *name) {
  motion_push(AX_A, HOME_INTERVAL, 0, 8000, dir_a);
  motion_push(AX_B, HOME_INTERVAL, 0, 8000, dir_b);
  motion_run(1);
  wait_idle_serviced();
  motion_run(0);
  if (!(motion_status(flag_axis) & MOTION_STATUS_ENDSTOP)) fail(name, 0, 1);
  DEV_WRITE(MOTION_AXIS(AX_A) + MOTION_STATUS, MOTION_STATUS_ENDSTOP);
  DEV_WRITE(MOTION_AXIS(AX_B) + MOTION_STATUS, MOTION_STATUS_ENDSTOP);
}

static void home(void) {
  // DIR 0 moves towards every endstop; all of them stop their axes.
  uint32_t cfg = MOTION_CONFIG_ENDSTOP_HIGH | MOTION_CONFIG_ENDSTOP_STOP;
  motion_corexy(1);
  motion_config(AX_A, cfg);  // as the X endstop's settings in CoreXY mode
  motion_config(AX_B, cfg);  // as the Y endstop's
  motion_config(AX_Z, cfg);
  motion_config(AX_E, 0);
  DEV_WRITE(MOTION_ENABLE, 0xF);

  // Z: the hardware stops the axis on the endstop.
  motion_push(AX_Z, HOME_INTERVAL, 0, 4000, 0);
  motion_run(1);
  wait_idle_serviced();
  motion_run(0);
  if (!(motion_status(AX_Z) & MOTION_STATUS_ENDSTOP)) fail("Z homing: endstop stop", 0, 1);
  DEV_WRITE(MOTION_AXIS(AX_Z) + MOTION_STATUS, MOTION_STATUS_ENDSTOP);

  home_xy(AX_A, 0, 0, "X homing: endstop stop");  // X-: A-, B-
  home_xy(AX_B, 0, 1, "Y homing: endstop stop");  // Y-: A-, B+
  for (int a = 0; a < MOTION_AXES; a++) motion_set_position(a, 0);
  puts("printer_sil: homed\n");
}

// One straight XY move of (dx, dy) whole steps of A and B at 50 mm/s, with
// `esteps` extruder steps spread over it.
static void move(int32_t da, int32_t db, uint16_t esteps) {
  int32_t n = da > 0 ? da : -da;
  if ((db > 0 ? db : -db) > n) n = db > 0 ? db : -db;
  uint32_t dur = (uint32_t)n * HOME_INTERVAL;
  if (da) motion_push(AX_A, dur / (uint32_t)(da > 0 ? da : -da), 0, (uint16_t)(da > 0 ? da : -da), da > 0);
  if (db) motion_push(AX_B, dur / (uint32_t)(db > 0 ? db : -db), 0, (uint16_t)(db > 0 ? db : -db), db > 0);
  if (esteps) motion_push(AX_E, dur / esteps, 0, esteps, 1);
  motion_run(1);
  wait_idle_serviced();
  motion_run(0);
}

// --------------------------------------------------------------- camera ---

// The camera sees 80 x 60 mm from the origin at 4 px/mm (the model's default
// window), so the printed L, X 0-2 mm at Y 0 and Y 0-2 mm at X 2, lies in
// the top-left 12 x 12 pixels.
#define CAM_W 320
#define CAM_H 240
#define CH_LED 15
#define BRIGHT 128
#define L_BOX 12

// Capture one frame with the LED ring on, kicking the heater watchdog while
// it runs (the LED ring is a watchdog-gated channel, like the heaters).
static uint32_t capture(void) {
  heater_set(CH_LED, PWM_TOP + 1);
  DEV_WRITE(CAMERA_BASE + CAM_WIDTH, CAM_W);
  DEV_WRITE(CAMERA_BASE + CAM_HEIGHT, CAM_H);
  DEV_WRITE(CAMERA_BASE + CAM_CTRL, CAM_CTRL_CAPTURE);
  uint32_t st;
  do {
    wdog_kick(WDOG_BASE);
    st = DEV_READ(CAMERA_BASE + CAM_STATUS);
  } while (st & CAM_STATUS_BUSY);
  heater_set(CH_LED, 0);
  return st;
}

// Check the layer image: bead where the L was printed, bare bed elsewhere.
static void inspect_layer(void) {
  uint32_t st = capture();
  if (st != CAM_STATUS_DONE) {
    fail("camera capture status", (int32_t)st, CAM_STATUS_DONE);
    return;
  }
  const volatile uint8_t *fb = (const volatile uint8_t *)FBUF_BASE;
  int32_t in_box = 0, outside = 0, bed_sum = 0;
  for (uint32_t y = 0; y < CAM_H; y++) {
    for (uint32_t x = 0; x < CAM_W; x++) {
      uint8_t p = fb[y * CAM_W + x];
      if (p >= BRIGHT) {
        if (x < L_BOX && y < L_BOX) in_box++;
        else outside++;
      } else if (y >= L_BOX) {
        bed_sum += p;
      }
    }
    wdog_kick(WDOG_BASE);
  }
  puts("printer_sil: layer image: ");
  putdec(in_box);
  puts(" bead pixels at the L, ");
  putdec(outside);
  puts(" elsewhere, bed mean ");
  putdec(bed_sum / (int32_t)(CAM_W * (CAM_H - L_BOX)));
  putchar('\n');
  // About 2 x 4 mm of 0.4 mm bead at 4 px/mm: a few tens of pixels.
  if (in_box < 20) fail("bead pixels at the L", in_box, 20);
  if (outside != 0) fail("bead pixels away from the L", outside, 0);
}

// ----------------------------------------------------------------- main ---

int main(void) {
  puts("printer_sil: start\n");
  spi_init(&spi, SPI_FROM_BASE_ADDR(SPI0_BASE), 0);
  spi_set_div(&spi, 6);  // 4.17 MHz, within the MAX6675's 4.3 MHz
  spi_select(&spi, -1);

  for (int ch = CH_HOT; ch <= CH_CHAMBER; ch++) set_pwm_prescale(PWM_BASE, ch, PWM_PRESCALE);
  heaters_off();

  // Interlock windows (printer checklist S7): bed up to 110 C, chamber up to
  // 80 C; a reading at either rail (open or short) trips.
  tguard_window(TGUARD_BASE, TGUARD_BED, 2169, 4031);
  tguard_window(TGUARD_BASE, TGUARD_CHAMBER, 2989, 4031);
  tguard_arm(TGUARD_BASE);
  wdog_start(WDOG_BASE, 50000);  // 1 ms; service() kicks it far more often

  next_hot = next_bed = get_mcycle();
  home();

  // Heat all three and wait until they have held their band.
  uint32_t held = 0, start = bed_ticks;
  while (held < HOLD_TICKS && !sensor_fault) {
    uint32_t t = bed_ticks;
    while (bed_ticks == t) service();
    held = (in_band(&hot) && in_band(&bed) && in_band(&chamber)) ? held + 1 : 0;
    if (bed_ticks - start > HEAT_TIMEOUT) {
      fail("heat-up timeout (plant s)", (int32_t)(bed_ticks - start), HEAT_TIMEOUT);
      break;
    }
  }
  puts("printer_sil: at temperature after ");
  putdec((int32_t)(bed_ticks - start));
  puts(" s: hot end ");
  putdec(hot.temp_dc);
  puts(", bed ");
  putdec(bed.temp_dc);
  puts(", chamber ");
  putdec(chamber.temp_dc);
  puts(" (0.1 C)\n");
  if (failures) {
    heaters_off();
    puts("PRINTER_SIL: FAILED\n");
    sim_halt();
    return 1;
  }

  // Print an L: X +2 mm, then Y +2 mm, 0.2 mm above the bed, extruding about
  // 0.033 mm of filament per mm (0.4 x 0.2 mm bead from 1.75 mm filament).
  motion_push(AX_Z, HOME_INTERVAL, 0, 80, 1);  // Z +0.2 mm
  motion_run(1);
  wait_idle_serviced();
  motion_run(0);
  move(2 * STEPS_MM_AB, 2 * STEPS_MM_AB, 6);   // X +2: A +160, B +160
  int32_t worst = 0;
  const heater_t *hs[3] = {&hot, &bed, &chamber};
  for (int i = 0; i < 3; i++) {
    int32_t d = hs[i]->temp_dc - hs[i]->set_dc;
    if (d < 0) d = -d;
    if (d > worst) worst = d;
  }
  move(2 * STEPS_MM_AB, -2 * STEPS_MM_AB, 6);  // Y +2: A +160, B -160
  for (int i = 0; i < 3; i++) {
    int32_t d = hs[i]->temp_dc - hs[i]->set_dc;
    if (d < 0) d = -d;
    if (d > worst) worst = d;
  }
  if (worst > BAND * 10) fail("temperature during the print (0.1 C off)", worst, BAND * 10);

  if (motion_position(AX_A) != 320) fail("A position", motion_position(AX_A), 320);
  if (motion_position(AX_B) != 0) fail("B position", motion_position(AX_B), 0);
  if (motion_position(AX_Z) != 80) fail("Z position", motion_position(AX_Z), 80);
  if (motion_position(AX_E) != 12) fail("E position", motion_position(AX_E), 12);

  uint32_t st = tguard_status(TGUARD_BASE);
  if (st & TGUARD_STATUS_TRIPPED) fail("interlock tripped (status)", (int32_t)st, 0);
  if (wdog_status(WDOG_BASE) & WDOG_STATUS_EXPIRED) fail("heater watchdog expired", 1, 0);

  heaters_off();
  DEV_WRITE(MOTION_ENABLE, 0);
  inspect_layer();
  puts("printer_sil: thermocouples differed by at most ");
  putdec(tc_max_diff);
  puts(" quarter degrees\n");
  puts(failures ? "PRINTER_SIL: FAILED\n" : "PRINTER_SIL: PASS\n");
  sim_halt();
  return 0;
}

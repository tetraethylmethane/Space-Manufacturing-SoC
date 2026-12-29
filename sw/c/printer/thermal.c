#include "thermal.h"

#include "config.h"
#include "demo_system.h"
#include "dev_access.h"
#include "fdir.h"
#include "protect.h"
#include "pwm.h"
#include "spi.h"
#include "telemetry.h"
#include "watchdog.h"
#include "xadc.h"

#define HOT_TICK (PLANT_S(1) / 4)  // hot end at 4 Hz
#define SLOW_TICK PLANT_S(1)       // bed and chamber at 1 Hz

typedef struct {
  int ch;
  int32_t limit_c;
  int32_t rise_s;
  int32_t kp;       // duty (1/256) per degree
  int32_t down;     // reference fall per control tick, hundredths
  int32_t target;   // tenths of a degree, 0 = off
  int32_t ref;      // the controller's reference, hundredths: ramps down
                    // to a lower target, jumps up to a higher one
  int32_t ceil;     // runaway limit base, tenths: the target, or while
                    // cooling to it the lowest temperature since the change
  int32_t temp;     // tenths, -1 before the first reading
  int32_t integ;    // integral of the error in tenths; duty = integ / 160
  int32_t duty;     // the last output, 0 to PWM_TOP + 1
  // Checks.
  int holding;          // has reached the band since the set point changed
  uint32_t settled_s;   // seconds in band so far
  int32_t rise_ref;     // temperature at the start of the heating window
  uint32_t rise_since;  // ... and when
  uint32_t low_since;   // first second below target - DROP_C while holding
} heater_t;

static heater_t heaters[HEATERS] = {
    {CH_HOT, MAX_HOT_C, RISE_HOT_S, 8, DOWN_HOT_CS / 4, 0, 0, 0, -1, 0, 0, 0, 0, 0, 0, 0},
    {CH_BED, MAX_BED_C, RISE_BED_S, 16, DOWN_BED_CS, 0, 0, 0, -1, 0, 0, 0, 0, 0, 0, 0},
    {CH_CHAMBER, MAX_CHAMBER_C, RISE_CHAMBER_S, 16, DOWN_CHAMBER_CS, 0, 0, 0, -1, 0, 0, 0, 0, 0, 0, 0},
};

static spi_t spi;
static uint32_t next_hot, next_slow, seconds, next_telem;
static int shut;

static void pwm_out(int ch, int32_t duty) {
  if (duty < 0) duty = 0;
  if (duty > PWM_TOP + 1) duty = PWM_TOP + 1;
  set_pwm(PWM_FROM_ADDR_AND_INDEX(PWM_BASE, ch), PWM_TOP, (uint32_t)duty);
}

void thermal_shutdown(void) {
  shut = 1;
  for (int i = 0; i < HEATERS; i++) {
    heaters[i].target = 0;
    pwm_out(heaters[i].ch, 0);
  }
}

uint32_t thermal_seconds(void) { return seconds; }

int thermal_set(int heater, int32_t celsius) {
  heater_t *h = &heaters[heater];
  if (celsius < 0 || celsius > h->limit_c) return -1;
  if (shut && celsius) return -1;
  int32_t t = celsius * 10;
  // Up, or from off: the reference jumps. Down: it ramps from where it is,
  // and the whole present output moves into the integral (bumpless), so the
  // heater keeps the higher set point's power until the ramp ends.
  if (t >= h->target || !h->target) h->ref = t * 10;
  else h->integ = 160 * h->duty;
  h->ceil = (h->temp > t) ? h->temp : t;
  h->target = t;
  h->holding = 0;
  h->settled_s = 0;
  h->rise_ref = h->temp;
  h->rise_since = seconds;
  h->low_since = 0;
  if (!celsius) {
    h->integ = 0;
    pwm_out(h->ch, 0);
  }
  return 0;
}

int32_t thermal_target(int heater) { return heaters[heater].target / 10; }
int32_t thermal_temp(int heater) { return heaters[heater].temp; }

int thermal_settled(int heater) {
  const heater_t *h = &heaters[heater];
  return h->target == 0 || h->settled_s >= SETTLE_S;
}

// PI on the error in tenths of a degree, from the ramped reference. The
// integral runs only while the output is not saturated (anti-windup) and is
// held while the reference ramps down, so it ends the ramp at the higher
// set point's duty (see thermal_set) and the temperature reaches the lower
// one from above.
static void control(heater_t *h) {
  if (!h->target || shut) {
    pwm_out(h->ch, 0);
    return;
  }
  int ramping = 0;
  if (h->ref > h->target * 10) {
    h->ref -= h->down;
    if (h->ref < h->target * 10) h->ref = h->target * 10;
    ramping = 1;
  }
  int32_t e = h->ref / 10 - h->temp;
  int32_t u = h->kp * e / 10 + h->integ / 160;
  if (!ramping && u > 0 && u < PWM_TOP + 1) {
    h->integ += e;
    if (h->integ < 0) h->integ = 0;
    if (h->integ > 160 * (PWM_TOP + 1)) h->integ = 160 * (PWM_TOP + 1);
    u = h->kp * e / 10 + h->integ / 160;
  }
  if (u < 0) u = 0;
  if (u > PWM_TOP + 1) u = PWM_TOP + 1;
  h->duty = u;
  pwm_out(h->ch, u);
}

// The checks, once per plant second for every heater.
static void check(int i) {
  heater_t *h = &heaters[i];
  if (h->temp < 0) return;
  // After a lower set point the limit follows the temperature down, so a
  // heater cooling to it is not taken for a runaway.
  if (h->temp < h->ceil) h->ceil = h->temp > h->target ? h->temp : h->target;
  if (h->temp > h->limit_c * 10 || (h->target && h->temp > h->ceil + OVERSHOOT_C * 10)) {
    fdir_fault(FAULT_OVER_TEMP, i);
    return;
  }
  if (!h->target) return;
  int32_t d = h->temp - h->target;
  if (d >= -BAND_C * 10 && d <= BAND_C * 10) {
    h->holding = 1;
    h->settled_s++;
  } else {
    h->settled_s = 0;
  }
  if (!h->holding) {
    // Heating: far below the set point, it must keep rising.
    if (h->temp >= h->rise_ref + RISE_C * 10 || -d <= 10 * 10) {
      h->rise_ref = h->temp;
      h->rise_since = seconds;
    } else if (seconds - h->rise_since >= (uint32_t)h->rise_s) {
      fdir_fault(FAULT_HEAT_STALLED, i);
    }
  } else if (-d > DROP_C * 10) {
    if (!h->low_since) h->low_since = seconds;
    if (seconds - h->low_since >= DROP_S) fdir_fault(FAULT_TEMP_DROP, i);
  } else {
    h->low_since = 0;
  }
}

// One MAX6675 word: quarter degrees, -1 open thermocouple, -2 SPI failure.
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
// from 1.0 V).
static const uint16_t ntc_table[31] = {
    4039, 4023, 4002, 3977, 3947, 3912, 3869, 3820, 3762, 3696, 3621,
    3537, 3444, 3342, 3232, 3114, 2989, 2859, 2724, 2586, 2447, 2307,
    2169, 2033, 1901, 1773, 1650, 1533, 1423, 1319, 1221};

static int32_t ntc_tenths(uint32_t code) {
  if (code > ntc_table[0] || code < ntc_table[30]) return -1;
  int i = 0;
  while (code < ntc_table[i + 1]) i++;
  int32_t span = ntc_table[i] - ntc_table[i + 1];
  return i * 50 + (int32_t)(ntc_table[i] - code) * 50 / span;
}

static void telemetry(void) {
  tel_begin('T');
  for (int i = 0; i < HEATERS; i++) tel_tenths(heaters[i].temp);
  tel_int(xadc_temp_mc(XADC_BASE) / 1000);
  // Chamber pressure: the gauge's raw code (VAUX2); the host converts it,
  // since the curve belongs to the gauge (spec 3, checklist C4).
  tel_int((int32_t)xadc_code(XADC_BASE, XADC_VAUX(2)));
  tel_end();
  tel_errors();
}

void thermal_init(void) {
  spi_init(&spi, SPI_FROM_BASE_ADDR(SPI0_BASE), 0);
  spi_set_div(&spi, 6);  // 4.17 MHz, within the MAX6675's 4.3 MHz
  spi_select(&spi, -1);
  for (int ch = CH_HOT; ch <= CH_LED; ch++) set_pwm_prescale(PWM_BASE, ch, PWM_PRESCALE);
  for (int i = 0; i < HEATERS; i++) pwm_out(heaters[i].ch, 0);
  pwm_out(CH_LED, 0);

  // Interlock windows (checklist S7): bed up to 110 C, chamber up to 80 C;
  // a reading at either rail (open or short) trips. Locked once armed.
  tguard_window(TGUARD_BASE, TGUARD_BED, 2169, 4031);
  tguard_window(TGUARD_BASE, TGUARD_CHAMBER, 2989, 4031);
  tguard_arm(TGUARD_BASE);
  // 1 s (spec 5). In simulation 1 plant second is only 10,000 clocks, less
  // than a burst of telemetry takes, because code does not run faster with
  // the plant; there it is 2 ms of clock (10 plant seconds).
  wdog_start(WDOG_BASE, SIL_SPEEDUP > 1 ? SYSCLK_FREQ / 500 : PLANT_S(1));
  next_hot = next_slow = next_telem = get_mcycle();
}

void thermal_service(void) {
  // Kicked here, in the control loop, so a stuck loop stops the kicks.
  wdog_kick(WDOG_BASE);
  uint32_t now = get_mcycle();
  if ((int32_t)(now - next_hot) >= 0) {
    int32_t t0 = tc_read(0), t1 = tc_read(1);
    // A read during a conversion restarts it, so the next read is timed
    // from the end of this one, never on a fixed schedule.
    next_hot = get_mcycle() + HOT_TICK;
    if (t0 == -2 || t1 == -2) {
      fdir_fault(FAULT_TC_SPI, t0 == -2 ? 0 : 1);
    } else if (t0 < 0 || t1 < 0) {
      fdir_fault(FAULT_TC_OPEN, t0 < 0 ? 0 : 1);
    } else {
      int32_t d = t0 > t1 ? t0 - t1 : t1 - t0;
      if (d > 40) fdir_fault(FAULT_TC_DISAGREE, d * 10 / 4);  // 10 C
      heaters[HEATER_HOT].temp = (t0 + t1) * 10 / 8;
      control(&heaters[HEATER_HOT]);
    }
  }
  if ((int32_t)(now - next_slow) >= 0) {
    next_slow += SLOW_TICK;
    seconds++;
    int32_t tb = ntc_tenths(xadc_code(XADC_BASE, XADC_VAUX(0)));
    int32_t tc = ntc_tenths(xadc_code(XADC_BASE, XADC_VAUX(8)));
    if (tb < 0) fdir_fault(FAULT_NTC_RANGE, HEATER_BED);
    if (tc < 0) fdir_fault(FAULT_NTC_RANGE, HEATER_CHAMBER);
    if (tb >= 0) heaters[HEATER_BED].temp = tb;
    if (tc >= 0) heaters[HEATER_CHAMBER].temp = tc;
    control(&heaters[HEATER_BED]);
    control(&heaters[HEATER_CHAMBER]);
    for (int i = 0; i < HEATERS; i++) check(i);

    uint32_t st = tguard_status(TGUARD_BASE);
    if (st & TGUARD_STATUS_TRIPPED) fdir_fault(FAULT_INTERLOCK, (int32_t)st);
    if (wdog_status(WDOG_BASE) & WDOG_STATUS_EXPIRED) fdir_fault(FAULT_HEATER_WDOG, 0);
  }
  if ((int32_t)(now - next_telem) >= 0) {
    next_telem += PLANT_S(TELEM_PERIOD_S);
    telemetry();
  }
}

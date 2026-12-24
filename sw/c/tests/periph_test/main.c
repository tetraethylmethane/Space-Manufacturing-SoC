// Peripheral test: timer, PWM, SPI, I2C, XADC, motion, the thermal
// interlock, heater watchdog, QSPI streamer, camera capture, error counters
// and system watchdog, run on the whole system. The system watchdog test ends
// in two SoC resets, after which the program continues from main.
//
// Prints "PASS <block>" or "FAIL <block>: <reason>" per block over the UART,
// then "periph_test: ALL PASS" or "periph_test: FAILED".
//
// The simulation build (periph_test_sim) relies on the loopbacks in
// dv/verilator/top_verilator.sv: SPI MOSI drives MISO, PWM channels 0-7
// drive the GPIO inputs, an EEPROM-like I2C target answers at 0x50, and an
// XADC model returns fixed readings (45.0 C, 1.00 V, 1.80 V, 1.00 V), and GPIO
// output 15 drives the X endstop. It halts the simulator when done.
//
// The board build (periph_test) needs a jumper from MOSI to MISO: J1 header
// pins 8 and 9 (doc/testing.md). It skips the PWM measurement (the GPIO inputs are switches
// there). With nothing on the I2C pins it only checks that an empty address
// gets no ACK, which fails if SCL or SDA is stuck low. The XADC readings must
// be within the Spartan-7 operating ranges. The motion test runs without
// motors (STEP/DIR are on PMODD) and skips the endstop check.
// Afterwards it keeps running: the timer interrupt toggles LED 4
// once a second and prints the tick count, and the RGB LEDs fade.

#include <stdbool.h>

#include "camera.h"
#include "demo_system.h"
#include "dev_access.h"
#include "i2c.h"
#include "motion.h"
#include "protect.h"
#include "pwm.h"
#include "qspi.h"
#include "sem.h"
#include "spi.h"
#include "timer.h"
#include "watchdog.h"
#include "xadc.h"

static int failures;

static void putdec(uint32_t v) {
  char buf[11];
  int i = 0;
  do {
    buf[i++] = '0' + v % 10;
    v /= 10;
  } while (v);
  while (i) putchar(buf[--i]);
}

static void fail(const char *block, const char *why, uint32_t got, uint32_t expected) {
  puts("FAIL ");
  puts(block);
  puts(": ");
  puts(why);
  puts(" (got ");
  putdec(got);
  puts(", expected ");
  putdec(expected);
  puts(")\n");
  failures++;
}

static void pass(const char *block) {
  puts("PASS ");
  puts(block);
  putchar('\n');
}

static bool within(uint32_t got, uint32_t expected, uint32_t tol) {
  return got + tol >= expected && got <= expected + tol;
}

// ---------------------------------------------------------------- timer ---

#define TICK_CYCLES 5000
#define NUM_TICKS 11

static volatile uint32_t ticks;
static volatile uint32_t tick_cycle[NUM_TICKS];
static volatile uint32_t bad_cause;
static uint64_t next_cmp;
static uint64_t tick_period;

static void set_timecmp(uint64_t t) {
  DEV_WRITE(TIMER_BASE + TIMER_MTIMECMP_REG, -1);
  DEV_WRITE(TIMER_BASE + TIMER_MTIMECMPH_REG, t >> 32);
  DEV_WRITE(TIMER_BASE + TIMER_MTIMECMP_REG, t);
}

void tick_handler(void) __attribute__((interrupt));

void tick_handler(void) {
  if (ticks < NUM_TICKS) {
    tick_cycle[ticks] = get_mcycle();
  }
  if (get_mcause() != 0x80000007) {
    bad_cause++;
  }
  // Advance by a fixed step from the last compare, not from "now", so
  // interrupt latency does not accumulate.
  next_cmp += tick_period;
  set_timecmp(next_cmp);
  ticks++;
}

static void wait_cycles(uint32_t n) {
  uint32_t start = get_mcycle();
  while (get_mcycle() - start < n) {
  }
}

static void test_timer(void) {
  int before = failures;

  // mtime and mcycle both count the system clock.
  uint32_t t0 = (uint32_t)timer_read(), c0 = get_mcycle();
  wait_cycles(20000);
  uint32_t t1 = (uint32_t)timer_read(), c1 = get_mcycle();
  if (!within(t1 - t0, c1 - c0, 40)) {
    fail("timer", "mtime and mcycle disagree over 20000 cycles", t1 - t0, c1 - c0);
  }

  // Periodic interrupt: NUM_TICKS interrupts, TICK_CYCLES apart.
  install_exception_handler(7, &tick_handler);
  ticks = 0;
  bad_cause = 0;
  tick_period = TICK_CYCLES;
  next_cmp = timer_read() + TICK_CYCLES;
  set_timecmp(next_cmp);
  enable_interrupts(TIMER_IRQ);
  set_global_interrupt_enable(1);

  uint32_t start = get_mcycle();
  while (ticks < NUM_TICKS && get_mcycle() - start < 20 * NUM_TICKS * TICK_CYCLES) {
  }
  disable_interrupts(TIMER_IRQ);

  if (ticks < NUM_TICKS) {
    fail("timer", "too few interrupts", ticks, NUM_TICKS);
  } else {
    for (int i = 1; i < NUM_TICKS; i++) {
      uint32_t gap = tick_cycle[i] - tick_cycle[i - 1];
      if (!within(gap, TICK_CYCLES, 50)) {
        fail("timer", "interrupt spacing in cycles", gap, TICK_CYCLES);
        break;
      }
    }
    uint32_t span = tick_cycle[NUM_TICKS - 1] - tick_cycle[0];
    if (!within(span, (NUM_TICKS - 1) * TICK_CYCLES, 50)) {
      fail("timer", "cycles across all interrupts", span, (NUM_TICKS - 1) * TICK_CYCLES);
    }
  }
  if (bad_cause) {
    fail("timer", "interrupts with wrong mcause", bad_cause, 0);
  }

  // Masked: a due compare must not interrupt until mie.MTIE is set again.
  uint32_t seen = ticks;
  set_timecmp(timer_read() + 100);
  wait_cycles(2000);
  if (ticks != seen) {
    fail("timer", "interrupt taken while masked", ticks - seen, 0);
  }
  enable_interrupts(TIMER_IRQ);
  wait_cycles(200);
  disable_interrupts(TIMER_IRQ);
  if (ticks != seen + 1) {
    fail("timer", "pending interrupt not taken once unmasked", ticks - seen, 1);
  }

  if (failures == before) pass("timer");
}

// ------------------------------------------------------------------ PWM ---

#ifdef PERIPH_TEST_SIM
#define PWM_MAX 100  // period 101 cycles; 101 is prime, so the sampling
                     // loop sweeps every phase evenly
#define PWM_SAMPLES (101 * 100)

static void test_pwm(void) {
  int before = failures;
  static const uint32_t width[8] = {0, 25, 50, 75, 101, 10, 90, 200};
  uint32_t high[8] = {0};

  for (int i = 0; i < 8; i++) {
    set_pwm(PWM_FROM_ADDR_AND_INDEX(PWM_BASE, i), PWM_MAX, width[i]);
  }
  // Channel 3 runs 10 times slower through its prescaler; its duty cycle must
  // not change (period 1,000 clocks instead of 100).
  set_pwm_prescale(PWM_BASE, 3, 9);
  wait_cycles(2000);

  for (int n = 0; n < PWM_SAMPLES; n++) {
    uint32_t in = read_gpio(GPIO_IN);
    for (int i = 0; i < 8; i++) high[i] += (in >> i) & 1;
  }

  for (int i = 0; i < 8; i++) {
    uint32_t on = width[i] > PWM_MAX + 1 ? PWM_MAX + 1 : width[i];
    uint32_t expected = PWM_SAMPLES / (PWM_MAX + 1) * on;
    if (!within(high[i], expected, PWM_SAMPLES / 50)) {  // 2 %
      fail("pwm", "high samples on a channel", high[i], expected);
    }
  }

  for (int i = 0; i < 8; i++) {
    set_pwm(PWM_FROM_ADDR_AND_INDEX(PWM_BASE, i), 0, 0);
  }
  set_pwm_prescale(PWM_BASE, 3, 0);
  if (failures == before) pass("pwm");
}
#endif

// ------------------------------------------------------------------ SPI ---

static void test_spi(void) {
  int before = failures;
  spi_t spi;
  spi_init(&spi, SPI_FROM_BASE_ADDR(SPI0_BASE), 0);

  for (uint32_t v = 0; v < 256; v++) {
    int r = spi_xfer_byte(&spi, v, 10000);
    if (r < 0) {
      fail("spi", "no byte back (are J1 pins 8 and 9 jumpered?)", v, v);
      break;
    }
    if ((uint32_t)r != v) {
      fail("spi", "loopback byte differs", r, v);
      break;
    }
  }

  // Thermocouple rate (DIV 6, 4.17 MHz): the loopback must still work, and
  // bytes must take longer than at the reset rate.
  uint32_t t_fast = get_mcycle();
  for (uint32_t v = 0; v < 32; v++) spi_xfer_byte(&spi, v, 10000);
  t_fast = get_mcycle() - t_fast;
  spi_set_div(&spi, 6);
  uint32_t t_slow = get_mcycle();
  for (uint32_t v = 0; v < 32; v++) {
    int r = spi_xfer_byte(&spi, v * 7, 10000);
    if (r != (int)((v * 7) & 0xFF)) {
      fail("spi", "loopback at DIV 6", r, (v * 7) & 0xFF);
      break;
    }
  }
  t_slow = get_mcycle() - t_slow;
  // 8 more clocks per bit; the per-byte software overhead is the same.
  if (t_slow < t_fast + 32 * 8 * 8) fail("spi", "DIV 6 not slower than DIV 2", t_slow, t_fast);
  spi_set_div(&spi, 2);

  // Chip selects: one low at a time, all high when deselected.
  spi_select(&spi, 1);
  if (DEV_READ(SPI0_BASE + SPI_CS_REG) != 0xD) fail("spi", "CS1 select", DEV_READ(SPI0_BASE + SPI_CS_REG), 0xD);
  spi_select(&spi, -1);
  if (DEV_READ(SPI0_BASE + SPI_CS_REG) != 0xF) fail("spi", "deselect", DEV_READ(SPI0_BASE + SPI_CS_REG), 0xF);
  if (failures == before) pass("spi");
}

// ------------------------------------------------------------------ I2C ---

#define I2C_EEPROM 0x50  // simulation target
#define I2C_NOBODY 0x31  // no device at this address in sim or on the board

static void test_i2c(void) {
  int before = failures;
  i2c_init(I2C_BASE, I2C_PRESCALE(SYSCLK_FREQ, 400000));

  uint8_t buf[5];
  int err = i2c_write(I2C_BASE, I2C_NOBODY, buf, 0);
  if (err != I2C_ERR_NACK) fail("i2c", "empty address was ACKed (SDA stuck low?)", err, I2C_ERR_NACK);

#ifdef PERIPH_TEST_SIM
  // Pointer 0x40, then four data bytes; read them back with a repeated START.
  const uint8_t out[5] = {0x40, 0xDE, 0xAD, 0xBE, 0xEF};
  err = i2c_write(I2C_BASE, I2C_EEPROM, out, 5);
  if (err) fail("i2c", "write to 0x50", err, 0);
  err = i2c_read_reg(I2C_BASE, I2C_EEPROM, 0x40, buf, 4);
  if (err) fail("i2c", "read from 0x50", err, 0);
  for (int i = 0; i < 4 && !err; i++) {
    if (buf[i] != out[i + 1]) fail("i2c", "read-back byte differs", buf[i], out[i + 1]);
  }
  // The byte after the written ones still holds the target's fill pattern.
  err = i2c_read_reg(I2C_BASE, I2C_EEPROM, 0x44, buf, 1);
  if (err || buf[0] != (0x44 ^ 0x5A)) fail("i2c", "pattern byte at 0x44", buf[0], 0x44 ^ 0x5A);
#endif
  if (failures == before) pass("i2c");
}

// ----------------------------------------------------------------- XADC ---

static void check_range(const char *what, int32_t v, int32_t lo, int32_t hi) {
  if (v < lo || v > hi) fail("xadc", what, (uint32_t)v, (uint32_t)lo);
}

static void test_xadc(void) {
  int before = failures;

  // Wait for two fresh passes so every register holds a real sample.
  uint32_t s0 = xadc_scans(XADC_BASE), n = 0;
  while (xadc_scans(XADC_BASE) - s0 < 2) {
    if (++n > 100000) {
      fail("xadc", "SCANS not counting", xadc_scans(XADC_BASE), s0 + 2);
      return;
    }
  }

  int32_t t = xadc_temp_mc(XADC_BASE);
  uint32_t vint = xadc_supply_mv(XADC_BASE, XADC_VCCINT);
  uint32_t vaux = xadc_supply_mv(XADC_BASE, XADC_VCCAUX);
  uint32_t vbram = xadc_supply_mv(XADC_BASE, XADC_VCCBRAM);
#ifdef PERIPH_TEST_SIM
  // The model's fixed readings, through the conversion formulas.
  check_range("temperature (mC)", t, 44500, 45500);
  check_range("VCCINT (mV)", vint, 995, 1005);
  check_range("VCCAUX (mV)", vaux, 1795, 1805);
  check_range("VCCBRAM (mV)", vbram, 995, 1005);
#else
  // Spartan-7 recommended ranges (VCCINT and VCCBRAM 1.0 V, VCCAUX 1.8 V,
  // each +-5 %); the die should be between room temperature and 85 C.
  check_range("temperature (mC)", t, 10000, 85000);
  check_range("VCCINT (mV)", vint, 950, 1050);
  check_range("VCCAUX (mV)", vaux, 1710, 1890);
  check_range("VCCBRAM (mV)", vbram, 950, 1050);
#endif
  puts("xadc: ");
  putdec(t / 1000);
  puts(" C, VCCINT ");
  putdec(vint);
  puts(" mV, VCCAUX ");
  putdec(vaux);
  puts(" mV, VCCBRAM ");
  putdec(vbram);
  puts(" mV, VP/VN (pot) ");
  putdec(xadc_input_mv(XADC_BASE, XADC_VPVN));
  puts(" mV\n");
#ifdef PERIPH_TEST_SIM
  check_range("VP/VN (mV)", xadc_input_mv(XADC_BASE, XADC_VPVN), 245, 255);
#endif
  if (failures == before) pass("xadc");
}

// --------------------------------------------------------------- motion ---

static void test_motion(void) {
  int before = failures;
  for (int a = 0; a < MOTION_AXES; a++) {
    motion_config(a, 0);
    motion_set_position(a, 0);
  }

  // 200 steps at 1000 clocks: 200,000 clocks from RUN to the last step.
  motion_run(0);
  motion_push(0, 1000, 0, 200, 1);
  uint32_t t0 = get_mcycle();
  motion_run(1);
  if (motion_wait_idle(1000000)) fail("motion", "constant move did not finish", 0, 0);
  uint32_t t = get_mcycle() - t0;
  if (!within(t, 200000, 2000)) fail("motion", "constant move clocks", t, 200000);
  if (motion_position(0) != 200) fail("motion", "X position", motion_position(0), 200);

  // Coordinated, accelerating moves on all four axes, started together:
  // each axis must end exactly where its segments say.
  motion_run(0);
  motion_push(0, 4000, -50, 40, 0);    // X back 40, speeding up
  motion_push(1, 3000, 0, 30, 1);      // Y forward 30
  motion_push(2, 1000, 0, 0, 1);       // Z dwells, then forward 10
  motion_push(2, 2000, 20, 10, 1);
  motion_push(3, 600, 0, 100, 1);      // E forward 100 then back 25
  motion_push(3, 600, 0, 25, 0);
  motion_run(1);
  if (motion_wait_idle(2000000)) fail("motion", "coordinated move did not finish", 0, 0);
  const int32_t want[MOTION_AXES] = {160, 30, 10, 75};
  for (int a = 0; a < MOTION_AXES; a++) {
    if (motion_position(a) != want[a]) fail("motion", "position after coordinated move", motion_position(a), want[a]);
  }

  // A full queue refuses the next segment instead of dropping it silently.
  motion_run(0);
  int pushed = 0;
  while (motion_push(1, 1000, 0, 1, 1) == 0 && pushed < 100) pushed++;
  if (pushed != MOTION_QUEUE_DEPTH) fail("motion", "segments accepted by an empty queue", pushed, MOTION_QUEUE_DEPTH);
  motion_abort();
  if (!(motion_status(1) & MOTION_STATUS_EMPTY)) fail("motion", "abort left the queue full", motion_status(1), 0);

#ifdef PERIPH_TEST_SIM
  // Hardware endstop on X (GPIO 15 in simulation): moving towards it stops at
  // once and flags; nothing is stepped while it stays active.
  motion_config(0, MOTION_CONFIG_ENDSTOP_STOP | MOTION_CONFIG_ENDSTOP_HIGH);
  motion_set_position(0, 0);
  motion_push(0, 500, 0, 1000, 0);
  motion_run(1);
  wait_cycles(500 * 20 + 100);
  set_outputs(GPIO_OUT, 1 << 15);
  wait_cycles(5000);
  int32_t p = motion_position(0);
  uint32_t st = motion_status(0);
  if (!(st & MOTION_STATUS_ENDSTOP) || (st & MOTION_STATUS_ACTIVE)) fail("motion", "endstop did not stop X", st, 0);
  if (p > -15 || p < -25) fail("motion", "X steps before the endstop", (uint32_t)-p, 20);
  set_outputs(GPIO_OUT, 0);
  DEV_WRITE(MOTION_AXIS(0) + MOTION_STATUS, MOTION_STATUS_ENDSTOP);
  motion_config(0, 0);
#endif
  motion_run(0);
  if (failures == before) pass("motion");
}

// ------------------------------------------------------------- watchdog ---

// In simulation PWM channel 11 is a heater channel and drives GPIO input 8, so
// the test also sees the gate itself. On the board only the registers are
// checked, and no heater channel is driven.
#define WDOG_TEST_TIMEOUT 20000

static void check_heater(const char *why, uint32_t expected) {
#ifdef PERIPH_TEST_SIM
  uint32_t got = (read_gpio(GPIO_IN) >> 8) & 1;
  if (got != expected) fail("watchdog", why, got, expected);
#else
  (void)why;
  (void)expected;
#endif
}

static void expect_wdog(const char *why, uint32_t expected) {
  uint32_t st = wdog_status(WDOG_BASE);
  if (st != expected) fail("watchdog", why, st, expected);
}

static void test_watchdog(void) {
  int before = failures;
#ifdef PERIPH_TEST_SIM
  set_pwm(PWM_FROM_ADDR_AND_INDEX(PWM_BASE, 11), 100, 200);  // always on
  wait_cycles(500);
#endif
  expect_wdog("status before enable", 0);
  check_heater("heater on before the watchdog is enabled", 0);

  wdog_start(WDOG_BASE, WDOG_TEST_TIMEOUT);
  wait_cycles(500);
  expect_wdog("status after enable", WDOG_STATUS_ARMED);
  check_heater("heater off while armed", 1);

  DEV_WRITE(WDOG_BASE + WDOG_CTRL, 0);
  DEV_WRITE(WDOG_BASE + WDOG_TIMEOUT, 5);
  if (DEV_READ(WDOG_BASE + WDOG_CTRL) != 1) fail("watchdog", "disabled by a write", 0, 1);
  if (DEV_READ(WDOG_BASE + WDOG_TIMEOUT) != WDOG_TEST_TIMEOUT) {
    fail("watchdog", "timeout changed while enabled", DEV_READ(WDOG_BASE + WDOG_TIMEOUT), WDOG_TEST_TIMEOUT);
  }

  for (int i = 0; i < 10; i++) {
    wdog_kick(WDOG_BASE);
    wait_cycles(WDOG_TEST_TIMEOUT / 4);
  }
  expect_wdog("status while kicked", WDOG_STATUS_ARMED);

  wait_cycles(WDOG_TEST_TIMEOUT * 2);
  expect_wdog("status after kicks stop", WDOG_STATUS_EXPIRED);
  check_heater("heater on after expiry", 0);
  if (wdog_expiries(WDOG_BASE) != 1) fail("watchdog", "expiry count", wdog_expiries(WDOG_BASE), 1);

  wdog_kick(WDOG_BASE);
  expect_wdog("a kick re-armed an expired watchdog", WDOG_STATUS_EXPIRED);
  wdog_clear(WDOG_BASE);
  expect_wdog("status after clear", WDOG_STATUS_ARMED);
  check_heater("heater off after clear", 1);

  DEV_WRITE(WDOG_BASE + WDOG_KICK, 0x12345678);  // a runaway write
  expect_wdog("status after a bad kick", WDOG_STATUS_EXPIRED | WDOG_STATUS_BAD_KICK);
  check_heater("heater on after a bad kick", 0);
  if (wdog_expiries(WDOG_BASE) != 2) fail("watchdog", "expiry count", wdog_expiries(WDOG_BASE), 2);

  // Left expired: heaters stay off from here on.
#ifdef PERIPH_TEST_SIM
  set_pwm(PWM_FROM_ADDR_AND_INDEX(PWM_BASE, 11), 0, 0);
#endif
  if (failures == before) pass("watchdog");
}

// ---------------------------------------------------------------- QSPI ---

// The flash must answer with the S25FL128S ID. In simulation the model's
// contents are a known function of the address, so single and quad reads are
// checked against it. On the board the contents are whatever was programmed:
// two fast reads must agree, and a quad read must match them when CR1 QUAD is
// set (it is not set by this test; flash writes are left to qspi_enable_quad).
#define QSPI_TEST_BYTES 256
static uint32_t qspi_buf[2][QSPI_TEST_BYTES / 4];

#ifdef PERIPH_TEST_SIM
static uint8_t flash_byte_at(uint32_t a) {
  return (uint8_t)(((a & 0xFF) * 0x1D) ^ ((a >> 8) & 0xFF) ^ (((a >> 16) & 0xF) << 4) ^
                   ((a >> 20) & 0xF) ^ 0xA5);
}

static void check_flash(const char *why, const uint32_t *buf, uint32_t addr, uint32_t len) {
  for (uint32_t i = 0; i < len; i++) {
    uint8_t got = (uint8_t)(buf[i / 4] >> (8 * (i % 4)));
    if (got != flash_byte_at(addr + i)) {
      fail("qspi", why, got, flash_byte_at(addr + i));
      return;
    }
  }
}
#endif

static bool same(const uint32_t *a, const uint32_t *b, uint32_t words) {
  for (uint32_t i = 0; i < words; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

static void test_qspi(void) {
  int before = failures;
  uint32_t id = qspi_read_small(QSPI_BASE, QSPI_CMD_READ_ID, 3);
  if (id != FLASH_ID_S25FL128S) fail("qspi", "flash ID", id, FLASH_ID_S25FL128S);
  uint32_t cr1 = qspi_read_small(QSPI_BASE, QSPI_CMD_READ_CR1, 1) & 0xFF;

#ifdef PERIPH_TEST_SIM
  const uint32_t addr = 0x123456;
#else
  const uint32_t addr = 0;
#endif
  const uint32_t words = QSPI_TEST_BYTES / 4;
  if (qspi_read(QSPI_BASE, QSPI_CMD_FAST_READ, addr, qspi_buf[0], QSPI_TEST_BYTES) != 0) {
    fail("qspi", "underflow on fast read", 1, 0);
  }
  qspi_set_div(QSPI_BASE, 3);
  qspi_read(QSPI_BASE, QSPI_CMD_FAST_READ, addr, qspi_buf[1], QSPI_TEST_BYTES);
  qspi_set_div(QSPI_BASE, 1);
  if (!same(qspi_buf[0], qspi_buf[1], words)) fail("qspi", "fast reads at two speeds differ", 0, 0);
#ifdef PERIPH_TEST_SIM
  check_flash("fast read data", qspi_buf[0], addr, QSPI_TEST_BYTES);
#endif

  if (cr1 & FLASH_CR1_QUAD) {
    uint32_t t = get_mcycle();
    qspi_read(QSPI_BASE, QSPI_CMD_QUAD_READ, addr, qspi_buf[1], QSPI_TEST_BYTES);
    t = get_mcycle() - t;
    if (!same(qspi_buf[0], qspi_buf[1], words)) fail("qspi", "quad read differs from fast read", 0, 0);
    puts("qspi: quad read of ");
    putdec(QSPI_TEST_BYTES);
    puts(" bytes in ");
    putdec(t);
    puts(" cycles\n");
  } else {
    puts("qspi: CR1 QUAD not set, quad read skipped\n");
  }
#ifdef PERIPH_TEST_SIM
  if (!(cr1 & FLASH_CR1_QUAD)) fail("qspi", "model CR1 QUAD", cr1, FLASH_CR1_QUAD);
#else
  puts("qspi: first word ");
  puthex(qspi_buf[0][0]);
  puts(", CR1 ");
  puthex(cr1);
  putchar('\n');
#endif
  if (failures == before) pass("qspi");
}

// --------------------------------------------------------------- Camera ---

// Simulation: the camera model sends 32 x 8 frames whose pixel (x, y) is
// Y(0, 0) + x + 3y. Board: if an OV7670 answers on SCCB, configure QVGA and
// capture one 320 x 240 frame; without a camera the test is skipped.
static void test_camera(void) {
  int before = failures;
#ifdef PERIPH_TEST_SIM
  const uint32_t w = 32, h = 8;
#else
  const uint32_t w = 320, h = 240;
  int err = ov7670_init_qvga(I2C_BASE);
  if (err == -1) {
    puts("SKIP camera: no OV7670 on SCCB\n");
    return;
  }
  if (err) {
    fail("camera", "OV7670 setup", (uint32_t)err, 0);
    return;
  }
  wait_cycles(SYSCLK_FREQ / 2);  // let exposure settle
#endif
  uint32_t st = cam_capture(CAMERA_BASE, w, h);
  if (st != CAM_STATUS_DONE) fail("camera", "capture status", st, CAM_STATUS_DONE);
  uint32_t lines = DEV_READ(CAMERA_BASE + CAM_LINES);
  if (lines != h) fail("camera", "lines", lines, h);

  const volatile uint8_t *fb = (const volatile uint8_t *)FBUF_BASE;
#ifdef PERIPH_TEST_SIM
  uint8_t y0 = fb[0];
  for (uint32_t y = 0; y < h; y++) {
    for (uint32_t x = 0; x < w; x++) {
      uint8_t exp = (uint8_t)(y0 + x + 3 * y);
      if (fb[y * w + x] != exp) {
        fail("camera", "pixel", fb[y * w + x], exp);
        y = h;
        break;
      }
    }
  }
#else
  uint32_t sum = 0;
  for (uint32_t i = 0; i < w * h; i += 64) sum += fb[i];
  puts("camera: mean grey ");
  putdec(sum / (w * h / 64));
  puts(", line length ");
  putdec(DEV_READ(CAMERA_BASE + CAM_LINE_LEN));
  putchar('\n');
#endif
  if (failures == before) pass("camera");
}

// ---------------------------------------------------- thermal interlock ---

// Runs before the watchdog test, which needs heater channel 11 let through.
// The die channel guards every heater; in simulation the XADC model reads
// 45 C, inside the default window. The bed and chamber inputs are not sampled
// in simulation (no aux channels), so with a short STALE they trip as stale,
// which exercises a real trip through the SoC. On the board they read
// whatever is on VAUX0 and VAUX8: with nothing fitted, near 0 V, which trips
// them low; their state is printed but not checked.
#define TGUARD_TEST_STALE 2000
#ifdef PERIPH_TEST_SIM
#define TG_HEATER (1u << 11)  // the heater channel looped back to GPIO input 8
#else
#define TG_HEATER (1u << 12)  // hot end, guarded only by the die channel
#endif

static void test_tguard(void) {
  int before = failures;
  uint32_t st = tguard_status(TGUARD_BASE);
  if (st != 0) fail("tguard", "status after reset", st, 0);
  if (DEV_READ(TGUARD_BASE + TGUARD_ALLOW) & TG_HEATER) fail("tguard", "heater allowed before arming", 1, 0);

  // The die reading arrives through the XADC reads of xadc_host.
  wait_cycles(5000);
  uint32_t die = DEV_READ(TGUARD_BASE + TGUARD_LAST(TGUARD_DIE));
#ifdef PERIPH_TEST_SIM
  if (die != 2586) fail("tguard", "die reading (45 C)", die, 2586);
  DEV_WRITE(TGUARD_BASE + TGUARD_STALE, TGUARD_TEST_STALE);
#else
  if (die < 2170 || die > 2911) fail("tguard", "die reading 0-85 C", die, 2586);
#endif
  tguard_arm(TGUARD_BASE);
  DEV_WRITE(TGUARD_BASE + TGUARD_LO(TGUARD_DIE), 0);
  DEV_WRITE(TGUARD_BASE + TGUARD_FILTER, 9);
  if (DEV_READ(TGUARD_BASE + TGUARD_LO(TGUARD_DIE)) != 1895) {
    fail("tguard", "window changed once armed", DEV_READ(TGUARD_BASE + TGUARD_LO(TGUARD_DIE)), 1895);
  }
  if (DEV_READ(TGUARD_BASE + TGUARD_FILTER) != 3) {
    fail("tguard", "filter changed once armed", DEV_READ(TGUARD_BASE + TGUARD_FILTER), 3);
  }
  wait_cycles(4 * TGUARD_TEST_STALE);
  st = tguard_status(TGUARD_BASE);
  if (!(st & TGUARD_STATUS_ARMED)) fail("tguard", "not armed", st, TGUARD_STATUS_ARMED);
  if (st & TGUARD_STATUS_TRIP(TGUARD_DIE)) fail("tguard", "die channel tripped", st, 0);
#ifdef PERIPH_TEST_SIM
  uint32_t want = TGUARD_STATUS_ARMED | TGUARD_STATUS_TRIPPED | TGUARD_STATUS_TRIP(0) |
                  TGUARD_STATUS_TRIP(1) | TGUARD_STATUS_STALE(0) | TGUARD_STATUS_STALE(1);
  if (st != want) fail("tguard", "bed and chamber stale", st, want);
  tguard_clear(TGUARD_BASE);
  if (tguard_status(TGUARD_BASE) != want) fail("tguard", "stale trips cleared", tguard_status(TGUARD_BASE), want);
#else
  puts("tguard: status 0x");
  puthex(st);
  puts(", bed ");
  putdec(DEV_READ(TGUARD_BASE + TGUARD_LAST(TGUARD_BED)));
  puts(", chamber ");
  putdec(DEV_READ(TGUARD_BASE + TGUARD_LAST(TGUARD_CHAMBER)));
  puts(", die ");
  putdec(die);
  putchar('\n');
#endif
  if (DEV_READ(TGUARD_BASE + TGUARD_TRIPS) == 0) {
#ifdef PERIPH_TEST_SIM
    fail("tguard", "trip count", 0, 1);
#endif
  }
  // Armed, die in range: the die-only heater waits only on the heater watchdog now.
  if (!(DEV_READ(TGUARD_BASE + TGUARD_ALLOW) & TG_HEATER)) fail("tguard", "heater blocked once armed", 0, 1);
  if (failures == before) pass("tguard");
}

// ------------------------------------------------------- error counters ---

// The heater watchdog test leaves two expiries; the interlock test at least
// one trip. A load from an unmapped address and a store to the read-only
// frame buffer each get an error response, which the core takes as an access
// fault; the handler below steps over the faulting instruction.
static volatile uint32_t bus_faults, bus_fault_cause;

void simple_exc_handler(void);  // demo_system.c, the default handler

void bus_fault_handler(void) __attribute__((interrupt));

void bus_fault_handler(void) {
  uint32_t mepc = get_mepc();
  bus_faults++;
  bus_fault_cause = get_mcause();
  asm volatile("csrw mepc, %0" : : "r"(mepc + 4));
}

static uint32_t load_word(uint32_t a) {
  uint32_t v;
  asm volatile(".option push\n.option norvc\nlw %0, 0(%1)\n.option pop" : "=r"(v) : "r"(a) : "memory");
  return v;
}

static void store_word(uint32_t a, uint32_t v) {
  asm volatile(".option push\n.option norvc\nsw %0, 0(%1)\n.option pop" : : "r"(v), "r"(a) : "memory");
}

static void test_errcnt(void) {
  int before = failures;
  for (int n = ERRCNT_ALERT_MINOR; n <= ERRCNT_BUS_ERROR; n++) {
    if (errcnt_read(FDIR_BASE, n) != 0) fail("errcnt", "alert or bus error before the test", errcnt_read(FDIR_BASE, n), 0);
  }
  if (errcnt_read(FDIR_BASE, ERRCNT_WDOG_EXPIRY) != 2) {
    fail("errcnt", "heater watchdog expiries", errcnt_read(FDIR_BASE, ERRCNT_WDOG_EXPIRY), 2);
  }
  uint32_t trips = errcnt_read(FDIR_BASE, ERRCNT_TGUARD_TRIP);
  if (trips > DEV_READ(TGUARD_BASE + TGUARD_TRIPS)) fail("errcnt", "more trips than the interlock", trips, 1);
#ifdef PERIPH_TEST_SIM
  if (trips == 0) fail("errcnt", "interlock trips", trips, 1);
#endif

  install_exception_handler(0, &bus_fault_handler);
  (void)load_word(0x20000000);
  if (bus_faults != 1 || bus_fault_cause != 5) fail("errcnt", "load access fault", bus_fault_cause, 5);
  store_word(FBUF_BASE, 0);
  if (bus_faults != 2 || bus_fault_cause != 7) fail("errcnt", "store access fault", bus_fault_cause, 7);
  install_exception_handler(0, &simple_exc_handler);
  if (errcnt_read(FDIR_BASE, ERRCNT_BUS_ERROR) != 2) {
    fail("errcnt", "bus errors counted", errcnt_read(FDIR_BASE, ERRCNT_BUS_ERROR), 2);
  }
  if (DEV_READ(FDIR_BASE + ERRCNT_SEEN) & ((1 << ERRCNT_ALERT_MINOR) | (1 << ERRCNT_ALERT_MAJOR) | (1 << ERRCNT_ALERT_BUS))) {
    fail("errcnt", "Ibex alert seen", DEV_READ(FDIR_BASE + ERRCNT_SEEN), 0);
  }
  DEV_WRITE(FDIR_BASE + ERRCNT_CLEAR, 0x1234);
  if (errcnt_read(FDIR_BASE, ERRCNT_BUS_ERROR) != 2) fail("errcnt", "cleared without the key", 0, 2);
  if (failures == before) pass("errcnt");
}

// -------------------------------------------------------------- ECC RAM ---

// Only in the hardened builds (the scrubber's CTRL reads 0 in the baseline).
// Bits are flipped in RAM with the scrubber's injection hook. Run once for
// each RAM: words in the instruction RAM (a section of their own) through
// its scrubber at SCRUB_BASE, and in the data RAM (.bss) through DSCRUB_BASE.
static volatile uint32_t ecc_iword[4] __attribute__((section(".iram_bss")));
static volatile uint32_t ecc_dword[4];

static bool wait_reg_above(uint32_t reg, uint32_t value, uint32_t cycles) {
  uint32_t start = get_mcycle();
  while (DEV_READ(reg) <= value) {
    if (get_mcycle() - start > cycles) return false;
  }
  return true;
}

static void test_ecc(const char *name, uint32_t scrub, volatile uint32_t *ecc_word, int ev_ce, int ev_ue) {
  if (DEV_READ(scrub + SCRUB_CTRL) == 0) {
    puts("SKIP ");
    puts(name);
    puts(" (not in this build)\n");
    return;
  }
  int before = failures;
  if (DEV_READ(scrub + SCRUB_STATUS) != 1) fail(name, "power-on pass not done", 0, 1);
  DEV_WRITE(scrub + SCRUB_CTRL, 0);  // scrubber off while flipping bits

  // A single flipped bit is corrected on the way out and counted.
  ecc_word[1] = 0x12345678;
  uint32_t corr0 = DEV_READ(scrub + SCRUB_CORRECTED);
  uint32_t ce0 = errcnt_read(FDIR_BASE, ev_ce);
  ecc_inject(scrub, (uint32_t)&ecc_word[1], 1u << 13, 0);
  if (ecc_word[1] != 0x12345678) fail(name, "single flip not corrected", ecc_word[1], 0x12345678);
  if (DEV_READ(scrub + SCRUB_CORRECTED) != corr0 + 1) {
    fail(name, "correction not counted", DEV_READ(scrub + SCRUB_CORRECTED), corr0 + 1);
  }
  if (errcnt_read(FDIR_BASE, ev_ce) <= ce0) fail(name, "error counter", 0, 1);
  // A byte store onto it merges with the corrected word.
  ((volatile uint8_t *)&ecc_word[1])[0] = 0xAA;
  if (ecc_word[1] != 0x123456AA) fail(name, "byte store onto a flipped word", ecc_word[1], 0x123456AA);

  // The scrubber writes a corrected word back.
  ecc_word[2] = 0xCAFEF00D;
  ecc_inject(scrub, (uint32_t)&ecc_word[2], 0, 1u << 3);  // a check bit
  uint32_t fixed0 = DEV_READ(scrub + SCRUB_FIXED);
  DEV_WRITE(scrub + SCRUB_INTERVAL, 0);
  DEV_WRITE(scrub + SCRUB_CTRL, 1);
  if (!wait_reg_above(scrub + SCRUB_FIXED, fixed0, 2000000)) fail(name, "scrubber did not fix the word", 0, 1);
  if (ecc_word[2] != 0xCAFEF00D) fail(name, "scrubbed word", ecc_word[2], 0xCAFEF00D);

  // Two flips: a load gets an access fault, a full store repairs the word.
  // In configuration 3 the core also checks the bus integrity bits, so the
  // same load raises a major alert and the system watchdog resets the SoC;
  // that case is left to the fault-injection campaign.
  if (DEV_READ(FDIR_BASE + ERRCNT_CONFIG) == 3) {
    puts(name);
    puts(": double flip not tried (bus integrity resets the SoC here)\n");
  } else {
    install_exception_handler(0, &bus_fault_handler);
    bus_faults = 0;
    uint32_t ue0 = DEV_READ(scrub + SCRUB_UNCORR);
    uint32_t ev0 = errcnt_read(FDIR_BASE, ev_ue);
    ecc_word[3] = 0x0F0F0F0F;
    ecc_inject(scrub, (uint32_t)&ecc_word[3], 0x00010001, 0);
    (void)load_word((uint32_t)&ecc_word[3]);
    if (bus_faults != 1 || bus_fault_cause != 5) fail(name, "double flip: load access fault", bus_fault_cause, 5);
    store_word((uint32_t)&ecc_word[3], 7);
    if (bus_faults != 1) fail(name, "full store onto a double flip faulted", bus_faults, 1);
    if (ecc_word[3] != 7) fail(name, "word not repaired by a full store", ecc_word[3], 7);
    install_exception_handler(0, &simple_exc_handler);
    if (DEV_READ(scrub + SCRUB_UNCORR) <= ue0) fail(name, "uncorrectable error not counted", 0, 1);
    if (errcnt_read(FDIR_BASE, ev_ue) <= ev0) fail(name, "uncorrectable error counter", 0, 1);
  }

  DEV_WRITE(scrub + SCRUB_INTERVAL, 255);
  if (failures == before) pass(name);
}

// --------------------------------------------------------------- data RAM ---

// The data RAM holds .data, .bss and the stack, so the rest of this test
// already runs from it. Here: its banks are distinct (words either side of
// each bank boundary, in the free space between .bss and the stack), and an
// access beyond the populated 48 KiB is a load or store access fault, not an
// alias of a lower word.
extern char _bss_end[], _stack_len[];

static void test_dram(void) {
  int before = failures;
  static const uint32_t edge[] = {0x23FFC, 0x24000, 0x27FFC, 0x28000};
  uint32_t stack_bottom = DRAM_BASE + DRAM_USED - (uint32_t)_stack_len;
  if ((uint32_t)_bss_end > edge[0] || edge[3] + 4 > stack_bottom) {
    puts("dram: bank edges overlap .bss or the stack, edges not tried\n");
  } else {
    for (int i = 0; i < 4; i++) store_word(edge[i], 0xD0A00000u + i);
    for (int i = 0; i < 4; i++) {
      uint32_t v = load_word(edge[i]);
      if (v != 0xD0A00000u + i) fail("dram", "bank edge word", v, 0xD0A00000u + i);
    }
  }

  install_exception_handler(0, &bus_fault_handler);
  bus_faults = 0;
  uint32_t errs0 = errcnt_read(FDIR_BASE, ERRCNT_BUS_ERROR);
  uint32_t low = load_word(DRAM_BASE);  // what an alias would hit
  (void)load_word(DRAM_BASE + DRAM_USED);
  if (bus_faults != 1 || bus_fault_cause != 5) fail("dram", "load beyond 48 KiB", bus_fault_cause, 5);
  store_word(DRAM_BASE + DRAM_USED + 0x4000, ~low);  // would alias DRAM_BASE
  if (bus_faults != 2 || bus_fault_cause != 7) fail("dram", "store beyond 48 KiB", bus_fault_cause, 7);
  (void)load_word(DRAM_BASE + 0x1FFFC);  // top of the window
  if (bus_faults != 3 || bus_fault_cause != 5) fail("dram", "load at the top of the window", bus_fault_cause, 5);
  install_exception_handler(0, &simple_exc_handler);
  if (load_word(DRAM_BASE) != low) fail("dram", "store beyond 48 KiB reached the RAM", load_word(DRAM_BASE), low);
  if (errcnt_read(FDIR_BASE, ERRCNT_BUS_ERROR) != errs0 + 3) {
    fail("dram", "bus errors counted", errcnt_read(FDIR_BASE, ERRCNT_BUS_ERROR), errs0 + 3);
  }
  if (failures == before) pass("dram");
}

// ------------------------------------------------------------------ SEM ---

// The SEM controller scrubs the configuration memory on the board. It must
// reach the observation state and keep its heartbeat going.
static void test_sem(void) {
#ifdef PERIPH_TEST_SIM
  puts("SKIP sem (no SEM controller in simulation)\n");
#else
  int before = failures;
  uint32_t t0 = get_mcycle();
  while (!(sem_status(SEM_BASE) & SEM_ST_OBSERVATION)) {
    if (get_mcycle() - t0 > 5u * SYSCLK_FREQ) break;
  }
  uint32_t st = sem_status(SEM_BASE);
  if (!(st & SEM_ST_OBSERVATION)) fail("sem", "not observing after 5 s, status", st, SEM_ST_OBSERVATION);
  uint32_t hb = DEV_READ(SEM_BASE + SEM_HEARTBEATS);
  wait_cycles(SYSCLK_FREQ / 100);
  if (DEV_READ(SEM_BASE + SEM_HEARTBEATS) == hb) fail("sem", "no heartbeat", hb, hb + 1);
  if (DEV_READ(SEM_BASE + SEM_UNCORR) != 0) fail("sem", "uncorrectable error reported", DEV_READ(SEM_BASE + SEM_UNCORR), 0);
  puts("sem: status 0x");
  puthex(st);
  puts(", corrections ");
  putdec(DEV_READ(SEM_BASE + SEM_CORRECTIONS));
  putchar('\n');
  if (failures == before) pass("sem");
#endif
}

// ------------------------------------------------------ system watchdog ---

// The last test, run only when everything before it passed, because it ends
// in a reset. Stage 1 lets the watchdog time out; the restarted program sees
// CAUSE = timeout, checks that the reset reached the SoC but not the error
// counters, and writes a bad kick. Stage 2 sees CAUSE = bad kick and runs an
// illegal instruction, which the default exception handler answers with a
// software reset. Stage 3 sees CAUSE = software and ends the test. The program restarts from main each time, without its .data being
// reloaded, so it keeps no state in initialised variables.
#define SYSWDT_TEST_TIMEOUT 200000

static void uart_drain(void) {
  for (int i = 0; i < 6; i++) {
    syswdt_kick(SYSWDT_BASE);
    wait_cycles(100000);
  }
}

static void test_syswdt_start(void) {
  if (DEV_READ(SYSWDT_BASE + SYSWDT_CTRL) != 0) fail("syswdt", "enabled at power-on", 1, 0);
  if (DEV_READ(SYSWDT_BASE + SYSWDT_RESETS) != 0) fail("syswdt", "resets at power-on", 1, 0);
  if (failures) return;
  syswdt_start(SYSWDT_BASE, SYSWDT_TEST_TIMEOUT);
  DEV_WRITE(SYSWDT_BASE + SYSWDT_TIMEOUT, 5);
  if (DEV_READ(SYSWDT_BASE + SYSWDT_TIMEOUT) != SYSWDT_TEST_TIMEOUT) {
    fail("syswdt", "timeout changed once enabled", DEV_READ(SYSWDT_BASE + SYSWDT_TIMEOUT), SYSWDT_TEST_TIMEOUT);
    return;
  }
  puts("syswdt: kicks stop, expect a reset\n");
  uart_drain();
  while (1) {
  }
}

// Returns true when the test is over (passed or failed).
static bool test_syswdt_restarted(uint32_t cause) {
  syswdt_kick(SYSWDT_BASE);
  puts("periph_test: restarted by the system watchdog, cause ");
  putdec(cause);
  putchar('\n');
  uint32_t resets = DEV_READ(SYSWDT_BASE + SYSWDT_RESETS);
  if (DEV_READ(SYSWDT_BASE + SYSWDT_CTRL) != 1) fail("syswdt", "disabled by its own reset", 0, 1);
  if (errcnt_read(FDIR_BASE, ERRCNT_SYSWDT_RESET) != resets) {
    fail("syswdt", "error counter of resets", errcnt_read(FDIR_BASE, ERRCNT_SYSWDT_RESET), resets);
  }
  if (cause == SYSWDT_CAUSE_TIMEOUT) {
    if (resets != 1) fail("syswdt", "reset count after the timeout", resets, 1);
    // The SoC was reset, the error counters were not.
    if (DEV_READ(TGUARD_BASE + TGUARD_CTRL) != 0) fail("syswdt", "interlock still armed", 1, 0);
    if (wdog_status(WDOG_BASE) != 0) fail("syswdt", "heater watchdog not reset", wdog_status(WDOG_BASE), 0);
    if (errcnt_read(FDIR_BASE, ERRCNT_WDOG_EXPIRY) != 2) {
      fail("syswdt", "error counts lost", errcnt_read(FDIR_BASE, ERRCNT_WDOG_EXPIRY), 2);
    }
    if (errcnt_read(FDIR_BASE, ERRCNT_BUS_ERROR) < 2) {
      fail("syswdt", "error counts lost", errcnt_read(FDIR_BASE, ERRCNT_BUS_ERROR), 2);
    }
    // The image loader ran after the reset. With no image in flash (the
    // simulation, and a board whose flash holds only the bitstream) it says so
    // and leaves the RAM alone.
    uint32_t rs = DEV_READ(RELOAD_BASE + RELOAD_STATUS) & 7;
    puts("syswdt: reload status ");
    putdec(rs);
    putchar('\n');
    if (rs == RELOAD_NONE) fail("syswdt", "image loader did not run", rs, RELOAD_NO_IMAGE);
#ifdef PERIPH_TEST_SIM
    if (rs != RELOAD_NO_IMAGE) fail("syswdt", "reload status", rs, RELOAD_NO_IMAGE);
#endif
    syswdt_clear_cause(SYSWDT_BASE);
    if (syswdt_cause(SYSWDT_BASE) != 0) fail("syswdt", "cause not cleared", syswdt_cause(SYSWDT_BASE), 0);
    if (failures) return true;
    puts("syswdt: bad kick, expect a reset\n");
    uart_drain();
    DEV_WRITE(SYSWDT_BASE + SYSWDT_KICK, 0x12345678);
    while (1) {
    }
  }
  if (cause == SYSWDT_CAUSE_BAD_KICK) {
    if (resets != 2) fail("syswdt", "reset count after the bad kick", resets, 2);
    // The resync deadline is idle (no triplicated core outvoted) and has its
    // reset value, 100 ms.
    if (syswdt_resync_pending(SYSWDT_BASE) != 0) {
      fail("syswdt", "resync pending", syswdt_resync_pending(SYSWDT_BASE), 0);
    }
    if (DEV_READ(SYSWDT_BASE + SYSWDT_RESYNC) != SYSCLK_FREQ / 10) {
      fail("syswdt", "resync deadline", DEV_READ(SYSWDT_BASE + SYSWDT_RESYNC), SYSCLK_FREQ / 10);
    }
    syswdt_clear_cause(SYSWDT_BASE);
    if (failures) return true;
    // An unexpected exception: the default handler resets the SoC.
    puts("syswdt: illegal instruction, expect a reset\n");
    uart_drain();
    asm volatile("unimp");
    fail("syswdt", "no reset after an exception", 0, 1);
    return true;
  }
  if (cause != SYSWDT_CAUSE_SOFTWARE) {
    fail("syswdt", "reset cause", cause, SYSWDT_CAUSE_SOFTWARE);
  } else if (resets != 3) {
    fail("syswdt", "reset count after the exception", resets, 3);
  }
  if (!failures) pass("syswdt");
  return true;
}

// ----------------------------------------------------------------- main ---

int main(void) {
  uint32_t cause = syswdt_cause(SYSWDT_BASE);
  if (cause != SYSWDT_CAUSE_NONE) {
    test_syswdt_restarted(cause);
  } else {
    puts("periph_test: start\n");
    test_timer();
#ifdef PERIPH_TEST_SIM
    test_pwm();
#endif
    test_spi();
    test_i2c();
    test_xadc();
    test_motion();
    test_tguard();
    test_watchdog();
    test_qspi();
    test_camera();
    test_errcnt();
    test_dram();
    test_ecc("ecc", SCRUB_BASE, ecc_iword, ERRCNT_ECC_CORRECTED, ERRCNT_ECC_UNCORRECTABLE);
    test_ecc("ecc_dram", DSCRUB_BASE, ecc_dword, ERRCNT_DRAM_CORRECTED, ERRCNT_DRAM_UNCORRECTABLE);
    test_sem();
    if (!failures) test_syswdt_start();  // does not return unless it fails
  }
  puts(failures ? "periph_test: FAILED\n" : "periph_test: ALL PASS\n");

#ifdef PERIPH_TEST_SIM
  // The UART has no TX-empty flag: wait long enough to drain a full 128-byte
  // FIFO (10 bits x 434 cycles per byte) before stopping the simulator.
  uart_drain();  // kicks the system watchdog while it waits
  sim_halt();
#else
  // Board: visible checks that keep running.
  ticks = 0;
  tick_period = SYSCLK_FREQ;  // one second
  next_cmp = timer_read() + tick_period;
  set_timecmp(next_cmp);
  enable_interrupts(TIMER_IRQ);

  uint32_t last = 0, level = 0;
  int step = 1;
  while (1) {
    if (ticks != last) {
      last = ticks;
      set_outputs(GPIO_OUT, (last & 1) << 4);
      puts("tick ");
      putdec(last);
      putchar('\n');
    }
    // Fade the RGB LEDs (PWM channels 0-5) up and down.
    for (int i = 0; i < 6; i++) {
      set_pwm(PWM_FROM_ADDR_AND_INDEX(PWM_BASE, i), 255, (i & 1) ? 255 - level : level);
    }
    syswdt_kick(SYSWDT_BASE);  // enabled by the system watchdog test
    level += step;
    if (level == 0 || level == 255) step = -step;
    wait_cycles(100000);
  }
#endif
  return 0;
}

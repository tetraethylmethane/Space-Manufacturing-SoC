#ifndef PROTECT_H__
#define PROTECT_H__

#include <stdint.h>

#include "dev_access.h"

// Protection blocks besides the heater watchdog (watchdog.h). All three use
// the same key as the heater watchdog.
#define PROTECT_KEY 0x5AFEC0DEu

// Thermal interlock (rtl/system/thermal_guard.sv). Guarded heaters are off
// until it is armed, and while a channel's reading is outside its window or
// stale. Arming locks the windows. Channel 0 is the bed thermistor (VAUX0),
// 1 the chamber thermistor (VAUX8), 2 the die temperature.
#define TGUARD_CTRL 0x00
#define TGUARD_STATUS 0x04
#define TGUARD_TRIPS 0x08
#define TGUARD_ALLOW 0x0C
#define TGUARD_FILTER 0x10
#define TGUARD_STALE 0x14
#define TGUARD_LO(n) (0x20 + 8 * (n))
#define TGUARD_HI(n) (0x24 + 8 * (n))
#define TGUARD_LAST(n) (0x60 + 4 * (n))

#define TGUARD_BED 0
#define TGUARD_CHAMBER 1
#define TGUARD_DIE 2

#define TGUARD_STATUS_ARMED (1 << 0)
#define TGUARD_STATUS_TRIPPED (1 << 1)
#define TGUARD_STATUS_TRIP(n) (1 << (8 + (n)))
#define TGUARD_STATUS_STALE(n) (1 << (16 + (n)))

// Window of channel n in raw 12-bit XADC codes. Ignored once armed.
static inline void tguard_window(uint32_t base, int n, uint32_t lo, uint32_t hi) {
  DEV_WRITE(base + TGUARD_LO(n), lo);
  DEV_WRITE(base + TGUARD_HI(n), hi);
}

static inline void tguard_arm(uint32_t base) { DEV_WRITE(base + TGUARD_CTRL, 1); }

// Clear the trips of channels that are back inside their window.
static inline void tguard_clear(uint32_t base) { DEV_WRITE(base + TGUARD_STATUS, PROTECT_KEY); }

static inline uint32_t tguard_status(uint32_t base) { return DEV_READ(base + TGUARD_STATUS); }

// System watchdog (rtl/system/sys_wdt.sv). Resets the SoC when not kicked,
// on a bad kick, on an Ibex major alert, when firmware asks (RESET), and at
// the resync deadline after a triplicated core outvotes a core. It stays
// enabled through its own resets; only a power-on reset disables it.
#define SYSWDT_CTRL 0x00
#define SYSWDT_TIMEOUT 0x04
#define SYSWDT_KICK 0x08
#define SYSWDT_CAUSE 0x0C
#define SYSWDT_COUNT 0x10
#define SYSWDT_RESETS 0x14
#define SYSWDT_RESET 0x18
#define SYSWDT_RESYNC 0x1C
#define SYSWDT_PENDING 0x20
#define SYSWDT_STREAK 0x24

#define SYSWDT_CTRL_ENABLE 1
#define SYSWDT_CTRL_RESYNC_OFF 2

#define SYSWDT_CAUSE_NONE 0
#define SYSWDT_CAUSE_TIMEOUT 1
#define SYSWDT_CAUSE_BAD_KICK 2
#define SYSWDT_CAUSE_FAULT 3
#define SYSWDT_CAUSE_SOFTWARE 4
#define SYSWDT_CAUSE_RESYNC 5

// Reset the SoC now. Does not return. The image loader reloads the program
// from flash first, if an image is there.
static inline void syswdt_reset(uint32_t base) {
  DEV_WRITE(base + SYSWDT_RESET, PROTECT_KEY);
  while (1) {
  }
}

// Triplicated core: non-zero when a core has been outvoted and the SoC will
// be reset to bring it back into step. Call syswdt_resync_point() where a
// reset is safe (between jobs, outputs idle) so it happens there rather than
// at the deadline.
static inline uint32_t syswdt_resync_pending(uint32_t base) { return DEV_READ(base + SYSWDT_PENDING); }

static inline void syswdt_resync_point(uint32_t base) {
  if (syswdt_resync_pending(base)) syswdt_reset(base);
}

static inline void syswdt_start(uint32_t base, uint32_t timeout) {
  DEV_WRITE(base + SYSWDT_TIMEOUT, timeout);
  DEV_WRITE(base + SYSWDT_CTRL, 1);
}

static inline void syswdt_kick(uint32_t base) { DEV_WRITE(base + SYSWDT_KICK, PROTECT_KEY); }

static inline uint32_t syswdt_cause(uint32_t base) { return DEV_READ(base + SYSWDT_CAUSE); }

static inline void syswdt_clear_cause(uint32_t base) { DEV_WRITE(base + SYSWDT_CAUSE, PROTECT_KEY); }

// Error counters (rtl/system/err_counters.sv). They survive a system watchdog
// reset.
#define ERRCNT_COUNT(n) (4 * (n))
#define ERRCNT_LEVEL 0x40
#define ERRCNT_SEEN 0x44
#define ERRCNT_CLEAR 0x48
#define ERRCNT_CONFIG 0x4C  // hardening configuration 0-4

#define ERRCNT_ALERT_MINOR 0
#define ERRCNT_ALERT_MAJOR 1
#define ERRCNT_ALERT_BUS 2
#define ERRCNT_BUS_ERROR 3
#define ERRCNT_WDOG_EXPIRY 4
#define ERRCNT_TGUARD_TRIP 5
#define ERRCNT_SYSWDT_RESET 6
#define ERRCNT_ECC_CORRECTED 7
#define ERRCNT_ECC_UNCORRECTABLE 8
#define ERRCNT_TMR_MISMATCH 9
#define ERRCNT_RELOAD 10
#define ERRCNT_SEM_CORRECTION 11
#define ERRCNT_SEM_UNCORRECTABLE 12
#define ERRCNT_DRAM_CORRECTED 13
#define ERRCNT_DRAM_UNCORRECTABLE 14
#define ERRCNT_PERIPH_TMR 15  // a voted peripheral copy disagreed (C2 and up)
#define ERRCNT_EVENTS 16

static inline uint32_t errcnt_read(uint32_t base, int n) { return DEV_READ(base + ERRCNT_COUNT(n)); }

static inline void errcnt_clear(uint32_t base) { DEV_WRITE(base + ERRCNT_CLEAR, PROTECT_KEY); }

// ECC RAM and scrubber (rtl/system/ram_ecc.sv). Only in the hardened builds;
// in the baseline every register reads 0 except STATUS (1).
#define SCRUB_CTRL 0x00
#define SCRUB_INTERVAL 0x04
#define SCRUB_ADDR 0x08
#define SCRUB_PASSES 0x0C
#define SCRUB_FIXED 0x10
#define SCRUB_CORRECTED 0x14
#define SCRUB_UNCORR 0x18
#define SCRUB_LAST 0x1C
#define SCRUB_STATUS 0x20
#define SCRUB_INJ_ADDR 0x24
#define SCRUB_INJ_DATA 0x28
#define SCRUB_INJ_CHECK 0x2C
#define SCRUB_INJECT 0x30

// Flip stored bits of the RAM word at addr (test only). base is the RAM's
// scrubber: SCRUB_BASE for the instruction RAM, DSCRUB_BASE for the data RAM.
static inline void ecc_inject(uint32_t base, uint32_t addr, uint32_t data_bits, uint32_t check_bits) {
  DEV_WRITE(base + SCRUB_INJ_ADDR, (addr & 0x1FFFF) >> 2);
  DEV_WRITE(base + SCRUB_INJ_DATA, data_bits);
  DEV_WRITE(base + SCRUB_INJ_CHECK, check_bits);
  DEV_WRITE(base + SCRUB_INJECT, PROTECT_KEY);
  while (DEV_READ(base + SCRUB_INJECT) & 1) {
  }
}

// Program reload from flash (rtl/system/img_loader.sv).
#define RELOAD_CTRL 0x00
#define RELOAD_FLASH_ADDR 0x04
#define RELOAD_STATUS 0x08
#define RELOAD_LOADS 0x0C
#define RELOAD_WORDS 0x10
#define RELOAD_CRC 0x14

#define RELOAD_NONE 0
#define RELOAD_LOADED 1
#define RELOAD_NO_IMAGE 2
#define RELOAD_TOO_LARGE 3
#define RELOAD_BAD_CRC 4

#endif  // PROTECT_H__

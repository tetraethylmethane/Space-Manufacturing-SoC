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
// on a bad kick, and on an Ibex major alert. It stays enabled through its own
// resets; only a power-on reset disables it.
#define SYSWDT_CTRL 0x00
#define SYSWDT_TIMEOUT 0x04
#define SYSWDT_KICK 0x08
#define SYSWDT_CAUSE 0x0C
#define SYSWDT_COUNT 0x10
#define SYSWDT_RESETS 0x14

#define SYSWDT_CAUSE_NONE 0
#define SYSWDT_CAUSE_TIMEOUT 1
#define SYSWDT_CAUSE_BAD_KICK 2
#define SYSWDT_CAUSE_FAULT 3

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

#define ERRCNT_ALERT_MINOR 0
#define ERRCNT_ALERT_MAJOR 1
#define ERRCNT_ALERT_BUS 2
#define ERRCNT_BUS_ERROR 3
#define ERRCNT_WDOG_EXPIRY 4
#define ERRCNT_TGUARD_TRIP 5
#define ERRCNT_SYSWDT_RESET 6
#define ERRCNT_EVENTS 8

static inline uint32_t errcnt_read(uint32_t base, int n) { return DEV_READ(base + ERRCNT_COUNT(n)); }

static inline void errcnt_clear(uint32_t base) { DEV_WRITE(base + ERRCNT_CLEAR, PROTECT_KEY); }

#endif  // PROTECT_H__

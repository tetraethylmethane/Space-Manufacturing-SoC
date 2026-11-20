#ifndef WATCHDOG_H__
#define WATCHDOG_H__

#include <stdint.h>

#include "dev_access.h"

// Heater watchdog (rtl/system/watchdog.sv). Heater PWM channels are held off
// unless the watchdog is enabled and has not expired. Once enabled it cannot
// be disabled until reset.
#define WDOG_CTRL 0x00
#define WDOG_TIMEOUT 0x04
#define WDOG_KICK 0x08
#define WDOG_STATUS 0x0C
#define WDOG_COUNT 0x10
#define WDOG_EXPIRIES 0x14

#define WDOG_KEY 0x5AFEC0DEu

#define WDOG_STATUS_EXPIRED (1 << 0)
#define WDOG_STATUS_ARMED (1 << 1)  // heaters allowed
#define WDOG_STATUS_BAD_KICK (1 << 2)

// Set the timeout in clocks and enable. The timeout cannot change afterwards.
static inline void wdog_start(uint32_t base, uint32_t timeout) {
  DEV_WRITE(base + WDOG_TIMEOUT, timeout);
  DEV_WRITE(base + WDOG_CTRL, 1);
}

static inline void wdog_kick(uint32_t base) { DEV_WRITE(base + WDOG_KICK, WDOG_KEY); }

// Re-arm after an expiry (heaters allowed again).
static inline void wdog_clear(uint32_t base) { DEV_WRITE(base + WDOG_STATUS, WDOG_KEY); }

static inline uint32_t wdog_status(uint32_t base) { return DEV_READ(base + WDOG_STATUS); }

static inline uint32_t wdog_expiries(uint32_t base) { return DEV_READ(base + WDOG_EXPIRIES); }

#endif  // WATCHDOG_H__

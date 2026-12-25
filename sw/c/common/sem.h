#ifndef SEM_H__
#define SEM_H__

#include <stdint.h>

#include "dev_access.h"

// SEM controller interface (rtl/system/sem_if.sv). On the board it talks to
// the SEM IP; in simulation every status bit reads 0 unless the behavioural
// model is on (dv/verilator/sem_model.sv, +sem_model=1).
#define SEM_STATUS 0x00
#define SEM_CORRECTIONS 0x04
#define SEM_UNCORR 0x08
#define SEM_HEARTBEATS 0x0C
#define SEM_INJ_LO 0x10
#define SEM_INJ_HI 0x14
#define SEM_INJECT 0x18
#define SEM_MON_TX 0x1C
#define SEM_MON_RX 0x20

#define SEM_ST_HEARTBEAT (1 << 0)
#define SEM_ST_INITIALIZATION (1 << 1)
#define SEM_ST_OBSERVATION (1 << 2)
#define SEM_ST_CORRECTION (1 << 3)
#define SEM_ST_CLASSIFICATION (1 << 4)
#define SEM_ST_INJECTION (1 << 5)
#define SEM_ST_ESSENTIAL (1 << 6)
#define SEM_ST_UNCORRECTABLE (1 << 7)
// All status pins low: the controller is idle.
#define SEM_ST_ACTIVE 0xFE

#define SEM_KEY 0x5AFEC0DEu

// Commands on the error injection interface, 40 bits, as in the SEM v4.1
// product guide (PG036, May 2022, Figures 3-14 to 3-16): Enter Idle 1110,
// Enter Observation 1010, each followed by don't-cares; the linear-address
// injection is 1100 0000 0, the SLR number (00 here, not an SSI device), the
// frame (17 bits, 0 to MF from the status report), the word (0-100) and the
// bit (0-31). Present a command only once the last one has completed.
#define SEM_CMD_ENTER_IDLE 0xE000000000ull
#define SEM_CMD_ENTER_OBSERVATION 0xA000000000ull
// Flip one bit: linear frame address (17 bits), word in the frame (0-100),
// bit in the word (0-31).
static inline uint64_t sem_cmd_inject(uint32_t lfa, uint32_t word, uint32_t bit) {
  return 0xC000000000ull | ((uint64_t)(lfa & 0x1FFFF) << 12) | ((word & 0x7F) << 5) | (bit & 0x1F);
}

static inline void sem_command(uint32_t base, uint64_t cmd) {
  DEV_WRITE(base + SEM_INJ_LO, (uint32_t)cmd);
  DEV_WRITE(base + SEM_INJ_HI, (uint32_t)(cmd >> 32));
  DEV_WRITE(base + SEM_INJECT, SEM_KEY);
}

static inline uint32_t sem_status(uint32_t base) { return DEV_READ(base + SEM_STATUS); }

// Monitor interface: ASCII commands in, reports out.
static inline void sem_monitor_send(uint32_t base, const char *s) {
  while (*s) {
    while (DEV_READ(base + SEM_MON_TX) & 1) {
    }
    DEV_WRITE(base + SEM_MON_TX, (uint8_t)*s++);
  }
}

// Returns the next byte from the controller, or -1 if there is none.
static inline int sem_monitor_getc(uint32_t base) {
  uint32_t v = DEV_READ(base + SEM_MON_RX);
  return (v & 0x100) ? (int)(v & 0xFF) : -1;
}

#endif  // SEM_H__

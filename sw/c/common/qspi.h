#ifndef QSPI_H__
#define QSPI_H__

#include <stdint.h>

// QSPI weight streamer (rtl/system/qspi_stream.sv) and the board's
// S25FL128S configuration flash.
#define QSPI_CTRL 0x00
#define QSPI_CMD 0x04
#define QSPI_ADDR 0x08
#define QSPI_LEN 0x0C
#define QSPI_DIV 0x10
#define QSPI_TXDATA 0x14
#define QSPI_STATUS 0x18
#define QSPI_DATA 0x1C
#define QSPI_REMAIN 0x20

#define QSPI_CTRL_START (1 << 0)
#define QSPI_CTRL_ABORT (1 << 1)

#define QSPI_STATUS_BUSY (1 << 0)
#define QSPI_STATUS_DONE (1 << 1)
#define QSPI_STATUS_UNDERFLOW (1 << 2)
#define QSPI_STATUS_ABORTED (1 << 3)
#define QSPI_STATUS_LEVEL(s) (((s) >> 8) & 0x1F)

// CMD: opcode [7:0], ADDR_EN [8], QUAD [9], DUMMY [15:12], TXLEN [18:16].
#define QSPI_CMD_ADDR (1u << 8)
#define QSPI_CMD_QUAD (1u << 9)
#define QSPI_CMD_DUMMY(n) ((uint32_t)(n) << 12)
#define QSPI_CMD_TX(n) ((uint32_t)(n) << 16)

#define QSPI_CMD_FAST_READ (0x0B | QSPI_CMD_ADDR | QSPI_CMD_DUMMY(8))
#define QSPI_CMD_QUAD_READ (0x6B | QSPI_CMD_ADDR | QSPI_CMD_QUAD | QSPI_CMD_DUMMY(8))
#define QSPI_CMD_READ_ID 0x9F
#define QSPI_CMD_READ_SR1 0x05
#define QSPI_CMD_READ_CR1 0x35

#define FLASH_ID_S25FL128S 0x182001u  // 0x01, 0x20, 0x18 as read
#define FLASH_CR1_QUAD (1 << 1)

// Where the weights start in flash. The bitstream (about 2.2 MB) sits at 0.
#define FLASH_WEIGHTS_BASE 0x400000u

// Read len bytes from flash address addr into dst (whole words; the last
// word is padded with zeros). cmd is QSPI_CMD_QUAD_READ or
// QSPI_CMD_FAST_READ. Returns 0, or -1 if the streamer reported an underflow.
int qspi_read(uint32_t base, uint32_t cmd, uint32_t addr, uint32_t *dst, uint32_t len);

// Run a command without an address that returns up to 4 bytes (ID, status).
uint32_t qspi_read_small(uint32_t base, uint32_t op, uint32_t len);

// Set CR1 QUAD (non-volatile; needed once per flash for quad reads).
// Returns the CR1 read back.
uint32_t qspi_enable_quad(uint32_t base);

static inline void qspi_set_div(uint32_t base, uint32_t div) {
  *(volatile uint32_t *)(base + QSPI_DIV) = div;
}

#endif  // QSPI_H__

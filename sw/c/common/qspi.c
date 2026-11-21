#include "qspi.h"

#include "dev_access.h"

static void wait_idle(uint32_t base) {
  while (DEV_READ(base + QSPI_CTRL) & QSPI_STATUS_BUSY) {
  }
}

static void start(uint32_t base, uint32_t cmd, uint32_t addr, uint32_t len) {
  wait_idle(base);
  DEV_WRITE(base + QSPI_CMD, cmd);
  DEV_WRITE(base + QSPI_ADDR, addr);
  DEV_WRITE(base + QSPI_LEN, len);
  DEV_WRITE(base + QSPI_CTRL, QSPI_CTRL_START);
}

int qspi_read(uint32_t base, uint32_t cmd, uint32_t addr, uint32_t *dst, uint32_t len) {
  uint32_t words = (len + 3) / 4;
  start(base, cmd, addr, len);
  while (words) {
    uint32_t n = QSPI_STATUS_LEVEL(DEV_READ(base + QSPI_STATUS));
    if (n > words) n = words;
    words -= n;
    while (n--) *dst++ = DEV_READ(base + QSPI_DATA);
  }
  wait_idle(base);
  return (DEV_READ(base + QSPI_STATUS) & QSPI_STATUS_UNDERFLOW) ? -1 : 0;
}

uint32_t qspi_read_small(uint32_t base, uint32_t op, uint32_t len) {
  start(base, op, 0, len);
  wait_idle(base);
  return DEV_READ(base + QSPI_DATA);
}

uint32_t qspi_enable_quad(uint32_t base) {
  uint32_t sr1 = qspi_read_small(base, QSPI_CMD_READ_SR1, 1) & 0xFF;
  uint32_t cr1 = qspi_read_small(base, QSPI_CMD_READ_CR1, 1) & 0xFF;
  if (cr1 & FLASH_CR1_QUAD) return cr1;
  start(base, 0x06, 0, 0);  // write enable
  DEV_WRITE(base + QSPI_TXDATA, sr1 | ((cr1 | FLASH_CR1_QUAD) << 8));
  start(base, 0x01 | QSPI_CMD_TX(2), 0, 0);  // write SR1, CR1
  while (qspi_read_small(base, QSPI_CMD_READ_SR1, 1) & 1) {  // WIP
  }
  return qspi_read_small(base, QSPI_CMD_READ_CR1, 1) & 0xFF;
}

// Copyright lowRISC contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

#ifndef SPI_H__
#define SPI_H__

#include "stdint.h"

#define SPI_TX_REG 0
#define SPI_STATUS_REG 4
#define SPI_RX_REG 8
#define SPI_DIV_REG 0xC  // SCK half period in clocks; reset 2 (12.5 MHz)
#define SPI_CS_REG 0x10  // chip-select pins, active low; reset all high

#define SPI_STATUS_TX_FULL 1 << 0
#define SPI_STATUS_TX_EMPTY 1 << 1
#define SPI_STATUS_RX_VALID 1 << 2
#define SPI_FROM_BASE_ADDR(addr) ((spi_reg_t)(addr))

typedef void *spi_reg_t;

typedef enum {
  spi_status_fifo_full  = SPI_STATUS_TX_FULL,
  spi_status_fifo_empty = SPI_STATUS_TX_EMPTY,
} spi_status_t;

typedef struct spi {
  spi_reg_t reg;
  uint32_t speed;
} spi_t;

void spi_init(spi_t *spi, spi_reg_t reg, uint32_t speed);
void spi_send_byte_blocking(spi_t *spi, char c);
spi_status_t spi_get_status(spi_t *spi);

void spi_wait_idle(spi_t *spi);
void spi_tx(spi_t *spi, const uint8_t *data, uint32_t len);

// Send one byte and return the byte clocked in while it was sent, or -1 if
// the transfer did not finish within `timeout` status polls.
int spi_xfer_byte(spi_t *spi, uint8_t c, uint32_t timeout);

// SCK rate: clock / (2 * half_period). Change it only when the TX FIFO is
// empty. half_period 6 gives 4.17 MHz from 50 MHz, within the MAX6675's 4.3.
void spi_set_div(spi_t *spi, uint8_t half_period);

// Drive chip select `cs` low (selected) with all others high, or all high
// with cs < 0.
void spi_select(spi_t *spi, int cs);

#endif  // SPI_H__

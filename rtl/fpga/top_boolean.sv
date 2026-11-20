// Copyright lowRISC contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// This is the top level SystemVerilog file that connects the IO on the board to the Ibex Demo System.
// Printer pins follow the pin plan in doc/chip-printer-spec.md, section 8.
module top_boolean (
  // These inputs are defined in data/pins_boolean.xdc
  input               IO_CLK,
  input               IO_RST,
  input  [15:0]       SW,
  input  [3:1]        BTN,
  output [15:0]       LED,
  output [5:0]        RGB_LED,
  input               UART_RX,
  output              UART_TX,
  output              SPI_MOSI,
  input               SPI_MISO,
  output              SPI_SCK,
  output [1:0]        SPI_CS_N,
  inout               I2C_SCL,
  inout               I2C_SDA,
  output [3:0]        MOTION_STEP,
  output [3:0]        MOTION_DIR,
  output              MOTION_EN_N,   // all drivers, active low
  input  [2:0]        ENDSTOP,       // X, Y, Z
  output [3:0]        HEATER,        // servo headers J4-J7: hot end, bed, chamber, LED ring
  output              HX711_SCK,
  input               HX711_DOUT,
  // XADC aux pairs, in VAUX order: 0 bed NTC (VAUX0), 1 piezo (VAUX1),
  // 2 chamber pressure (VAUX2), 3 chamber NTC (VAUX8), 4 MQ-135 (VAUX9).
  input  [4:0]        AIN_P,
  input  [4:0]        AIN_N
);
  localparam logic [15:0] AuxMask = 16'h0307;  // must match the AIN mapping below

  parameter SRAMInitFile = "";

  logic clk_sys, rst_sys_n;
  logic i2c_scl_oe, i2c_sda_oe;
  logic [1:0] unused_spi_cs;  // CS2 and CS3 are not needed
  logic [3:0] motion_en;
  logic [5:0] unused_pwm;     // PWM channels 6-11 have no pins

  // I2C pads are open drain: pull low or let the pull-up win.
  assign I2C_SCL = i2c_scl_oe ? 1'b0 : 1'bz;
  assign I2C_SDA = i2c_sda_oe ? 1'b0 : 1'bz;

  // Instantiating the Ibex Demo System.
  ibex_demo_system #(
    .GpiWidth(20),
    .GpoWidth(17),
    .PwmWidth(16),
    .XadcAuxMask(AuxMask),
    .HeaterMask(16'hF000),          // channels 12-15, gated by the watchdog
    .SRAMInitFile(SRAMInitFile)
  ) u_ibex_demo_system (
    //input
    .clk_sys_i(clk_sys),
    .rst_sys_ni(rst_sys_n),
    .gp_i({HX711_DOUT, SW, BTN}),   // HX711 DOUT is GPIO input bit 19
    .uart_rx_i(UART_RX),

    //output
    .gp_o({HX711_SCK, LED}),        // HX711 SCK is GPIO output bit 16
    // Heaters take PWM channels 12-15, above the 12 that the demos sweep,
    // so no demo program can switch a heater on.
    .pwm_o({HEATER, unused_pwm, RGB_LED}),
    .uart_tx_o(UART_TX),

    .spi_rx_i(SPI_MISO),
    .spi_tx_o(SPI_MOSI),
    .spi_sck_o(SPI_SCK),
    .spi_cs_no({unused_spi_cs, SPI_CS_N}),

    .i2c_scl_i(I2C_SCL),
    .i2c_scl_oe_o(i2c_scl_oe),
    .i2c_sda_i(I2C_SDA),
    .i2c_sda_oe_o(i2c_sda_oe),

    // ENABLE bit 0 drives the shared enable; channel 3 (E) has no endstop.
    .motion_step_o(MOTION_STEP),
    .motion_dir_o(MOTION_DIR),
    .motion_en_o(motion_en),
    .motion_endstop_i({1'b0, ENDSTOP}),

    .xadc_vauxp_i({6'b0, AIN_P[4:3], 5'b0, AIN_P[2:0]}),
    .xadc_vauxn_i({6'b0, AIN_N[4:3], 5'b0, AIN_N[2:0]}),

    .trst_ni(1'b1),
    .tms_i(),
    .tck_i(),
    .td_i(),
    .td_o()
  );

  assign MOTION_EN_N = ~motion_en[0];

  logic IO_RST_N;
  assign IO_RST_N = ~IO_RST;

  // Generating the system clock and reset for the FPGA.
  // Boolean has a 100 MHz clock.
  clkgen_xil7series clkgen(
    .IO_CLK,
    .IO_RST_N,
    .clk_sys,
    .rst_sys_n
  );

endmodule

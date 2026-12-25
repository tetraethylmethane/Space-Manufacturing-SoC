// Copyright lowRISC contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// This is the top level that connects the demo system to the virtual devices.
module top_verilator #(
  parameter logic [31:0] MemSize    = 128 * 1024,
  parameter logic [31:0] MemStart   = soc_pkg::IRAM_BASE,
  parameter int unsigned HardenConfig = 0  // 0-4, set by FuseSoC
) (input logic clk_i, rst_ni);

  localparam ClockFrequency = 50_000_000;
  localparam BaudRate       = 115_200;

  logic uart_sys_rx, uart_sys_tx;

  // Test loopbacks: SPI MOSI drives MISO, and PWM channels 0-7 drive the GPIO
  // inputs so firmware can measure duty cycle (sw/c/tests/periph_test).
  // Channel 11 is a heater channel, gated by the watchdog, and drives GPIO
  // input 8. An EEPROM-like I2C target answers at 0x50 on an open-drain bus.
  logic        spi_loop;
  logic [11:0] pwm;
  logic        unused_pwm;
  assign unused_pwm = ^pwm[10:8];

  logic i2c_scl_oe, i2c_sda_oe, tgt_scl_low, tgt_sda_low, i2c_scl, i2c_sda;
  assign i2c_scl = ~(i2c_scl_oe | tgt_scl_low);
  assign i2c_sda = ~(i2c_sda_oe | tgt_sda_low);

  // Motion: the pins are checked by the block test; here GPIO output 15 drives
  // the X endstop so the firmware can test the hardware stop.
  logic [3:0]  motion_step, motion_dir, motion_endstop;
  logic [15:0] gp_out;
  assign motion_endstop = {3'b000, gp_out[15]};
  logic        unused_motion;
  assign unused_motion = ^{motion_step, motion_dir, gp_out[14:0]};

  // SPI flash model with QUAD set, as on a board whose flash was programmed
  // for x4 reads. Lines nobody drives read high, like the board pull-ups.
  logic       qspi_sck, qspi_cs_n;
  logic [3:0] qspi_m_dq, qspi_m_oe, qspi_f_dq, qspi_f_oe, qspi_dq;
  for (genvar i = 0; i < 4; i++) begin : g_qspi_dq
    assign qspi_dq[i] = qspi_m_oe[i] ? qspi_m_dq[i] : qspi_f_oe[i] ? qspi_f_dq[i] : 1'b1;
  end

  qspi_flash_model #(.QuadInit(1'b1)) u_flash (
    .rst_ni,
    .sck_i  (qspi_sck),
    .cs_ni  (qspi_cs_n),
    .dq_i   (qspi_dq),
    .dq_o   (qspi_f_dq),
    .dq_oe_o(qspi_f_oe)
  );

  // OV7670 model running from the camera block's XCLK, sending 32 x 8 frames
  // (the firmware sets WIDTH and HEIGHT to match).
  logic       cam_xclk, cam_pclk, cam_href, cam_vsync;
  logic [7:0] cam_d;
  int         cam_frame;
  logic       unused_cam;

  logic [7:0]  sem_status, sem_txdata, sem_rxdata;
  logic        sem_strobe, sem_txwrite, sem_txfull, sem_rxread, sem_rxempty;
  logic [39:0] sem_address;
  assign unused_cam = ^cam_frame;

  ov7670_model u_cam (
    .rst_ni,
    .xclk_i      (cam_xclk),
    .width_i     (16'd32),
    .height_i    (16'd8),
    .short_line_i(16'hFFFF),
    .yodd_i      (1'b0),
    .pclk_o      (cam_pclk),
    .href_o      (cam_href),
    .vsync_o     (cam_vsync),
    .d_o         (cam_d),
    .frame_o     (cam_frame)
  );

  i2c_target #(.Addr(7'h50)) u_i2c_target (
    .clk_i,
    .rst_ni,
    .scl_i    (i2c_scl),
    .sda_i    (i2c_sda),
    .scl_low_o(tgt_scl_low),
    .sda_low_o(tgt_sda_low)
  );

  // Instantiating the Ibex Demo System.
  ibex_demo_system #(
    .GpiWidth       ( 9                   ),
    .HeaterMask     ( 12'h800             ),
    .GpoWidth       ( 16                  ),
    .PwmWidth       ( 12                  ),
    .ClockFrequency ( ClockFrequency      ),
    .BaudRate       ( BaudRate            ),
    .RegFile        ( ibex_pkg::RegFileFF ),
    .HardenConfig   ( HardenConfig        ),
    .MemSize        ( MemSize             ),
    .MemStart       ( MemStart            )
  ) u_ibex_demo_system (
    //Input
    .clk_sys_i (clk_i),
    .rst_sys_ni(rst_ni),
    .uart_rx_i (uart_sys_rx),

    //Output
    .uart_tx_o(uart_sys_tx),

    // tie off JTAG
    .trst_ni(1'b1),
    .tms_i  (1'b0),
    .tck_i  (1'b0),
    .td_i   (1'b0),
    .td_o   (    ),

    // Remaining IO
    .gp_i      ({pwm[11], pwm[7:0]}),
    .gp_o      (gp_out),
    .pwm_o     (pwm),
    .spi_rx_i  (spi_loop),
    .spi_tx_o  (spi_loop),
    .spi_sck_o ( ),
    .spi_cs_no ( ),
    .i2c_scl_i   (i2c_scl),
    .i2c_scl_oe_o(i2c_scl_oe),
    .i2c_sda_i   (i2c_sda),
    .i2c_sda_oe_o(i2c_sda_oe),
    .motion_step_o   (motion_step),
    .motion_dir_o    (motion_dir),
    .motion_en_o     ( ),
    .motion_endstop_i(motion_endstop),
    .xadc_vauxp_i    ('0),
    .xadc_vauxn_i    ('0),
    .qspi_sck_o      (qspi_sck),
    .qspi_cs_no      (qspi_cs_n),
    .qspi_dq_o       (qspi_m_dq),
    .qspi_dq_oe_o    (qspi_m_oe),
    .qspi_dq_i       (qspi_dq),
    .cam_xclk_o      (cam_xclk),
    .cam_pclk_i      (cam_pclk),
    .cam_href_i      (cam_href),
    .cam_vsync_i     (cam_vsync),
    .cam_d_i         (cam_d),
    // A behavioural SEM controller, off unless +sem_model=1 (sem_model.sv).
    .sem_status_i         (sem_status),
    .sem_inject_strobe_o  (sem_strobe),
    .sem_inject_address_o (sem_address),
    .sem_monitor_txdata_i (sem_txdata),
    .sem_monitor_txwrite_i(sem_txwrite),
    .sem_monitor_txfull_o (sem_txfull),
    .sem_monitor_rxdata_o (sem_rxdata),
    .sem_monitor_rxread_i (sem_rxread),
    .sem_monitor_rxempty_o(sem_rxempty)
  );

  sem_model u_sem_model (
    .clk_i,
    .rst_ni,
    .status_o        (sem_status),
    .inject_strobe_i (sem_strobe),
    .inject_address_i(sem_address),
    .txdata_o        (sem_txdata),
    .txwrite_o       (sem_txwrite),
    .txfull_i        (sem_txfull),
    .rxdata_i        (sem_rxdata),
    .rxread_o        (sem_rxread),
    .rxempty_i       (sem_rxempty)
  );

  // Virtual UART
  uartdpi #(
    .BAUD(BaudRate),
    .FREQ(ClockFrequency)
  ) u_uartdpi (
    .clk_i,
    .rst_ni,
    .active (1'b1       ),
    .tx_o   (uart_sys_rx),
    .rx_i   (uart_sys_tx)
  );
`ifdef FAULT_INJECT
  fault_inject #(.HardenConfig(HardenConfig)) u_fault_inject (
    .clk_i (clk_i),
    .rst_ni(rst_ni)
  );
`endif

endmodule

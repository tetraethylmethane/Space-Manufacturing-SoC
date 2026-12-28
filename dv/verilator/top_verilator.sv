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

`ifdef PRINTER_SIL
  // Software in the loop (sim_printer target): the printer model takes the
  // place of the loopbacks below, and the heater channels, heater masks and
  // XADC auxiliary inputs are those of the board (rtl/fpga/top_boolean.sv).
  localparam int          PwmW       = 16;
  localparam logic [15:0] HeaterM    = 16'hF000;
  localparam logic [15:0] BedM       = 16'h2000;
  localparam logic [15:0] ChamberM   = 16'h4000;
  localparam logic [15:0] AuxM       = 16'h0307;
`else
  localparam int          PwmW       = 12;
  localparam logic [15:0] HeaterM    = 16'h0800;
  localparam logic [15:0] BedM       = 16'h0000;
  localparam logic [15:0] ChamberM   = 16'h0000;
  localparam logic [15:0] AuxM       = 16'h0000;
`endif

  // Test loopbacks: SPI MOSI drives MISO, and PWM channels 0-7 drive the GPIO
  // inputs so firmware can measure duty cycle (sw/c/tests/periph_test).
  // Channel 11 is a heater channel, gated by the watchdog, and drives GPIO
  // input 8. An EEPROM-like I2C target answers at 0x50 on an open-drain bus.
  logic            spi_loop, spi_miso, spi_sck;
  logic [3:0]      spi_cs_n;
  logic [PwmW-1:0] pwm;
  logic            unused_pwm;
  logic [8:0]      gp_in;
  int              cam_px, cam_py;  // camera model: pixel of the next byte
  logic [7:0]      cam_pix;         // its Y, from the printer model
`ifdef PRINTER_SIL
  assign unused_pwm = ^{pwm[11:0], spi_loop, spi_cs_n[3:2]};
  assign gp_in      = '0;
`else
  assign unused_pwm = ^{pwm[10:8], spi_sck, spi_cs_n};
  assign spi_miso   = spi_loop;
  assign gp_in      = {pwm[11], pwm[7:0]};
`endif

  logic i2c_scl_oe, i2c_sda_oe, tgt_scl_low, tgt_sda_low, i2c_scl, i2c_sda;
  assign i2c_scl = ~(i2c_scl_oe | tgt_scl_low);
  assign i2c_sda = ~(i2c_sda_oe | tgt_sda_low);

  // Motion: the pins are checked by the block test; here GPIO output 15 drives
  // the X endstop so the firmware can test the hardware stop.
  logic [3:0]  motion_step, motion_dir, motion_en, motion_endstop;
  logic [15:0] gp_out;
  logic        unused_motion;
`ifdef PRINTER_SIL
  logic [2:0]  printer_endstop;
  logic [11:0] bed_code, chamber_code;
  assign motion_endstop = {1'b0, printer_endstop};  // X, Y, Z on channels 0-2, as on the board
  assign unused_motion  = ^gp_out;

  printer_model u_printer (
    .clk_i,
    .rst_ni,
    .step_i        (motion_step),
    .dir_i         (motion_dir),
    .en_i          (motion_en),
    .heater_i      (pwm[14:12]),
    .sck_i         (spi_sck),
    .cs_ni         (spi_cs_n[1:0]),
    .miso_o        (spi_miso),
    .endstop_o     (printer_endstop),
    .bed_code_o    (bed_code),
    .chamber_code_o(chamber_code),
    .led_i         (pwm[15]),
    .cam_x_i       (cam_px),
    .cam_y_i       (cam_py),
    .cam_pix_o     (cam_pix)
  );

  // The XADC model stands in for the XADC in simulation; its auxiliary
  // channel registers (DRP 0x10 + n) carry the thermistor readings.
  always @(posedge clk_i) begin
    u_ibex_demo_system.u_xadc_model.regs[7'h10] <= {bed_code, 4'h0};
    u_ibex_demo_system.u_xadc_model.regs[7'h18] <= {chamber_code, 4'h0};
  end
`else
  assign motion_endstop = {3'b000, gp_out[15]};
  assign unused_motion = ^{motion_step, motion_dir, motion_en, gp_out[14:0]};
`endif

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

  // With the printer model, full 320 x 240 frames of the image it renders.
`ifdef PRINTER_SIL
  localparam bit          CamExt = 1'b1;
  localparam logic [15:0] CamW = 16'd320, CamH = 16'd240;
`else
  localparam bit          CamExt = 1'b0;
  localparam logic [15:0] CamW = 16'd32, CamH = 16'd8;
  assign cam_pix = 8'h00;
  logic unused_cam_pix;
  assign unused_cam_pix = ^{cam_px, cam_py};
`endif

  ov7670_model #(.ExtPixels(CamExt)) u_cam (
    .rst_ni,
    .xclk_i      (cam_xclk),
    .width_i     (CamW),
    .height_i    (CamH),
    .short_line_i(16'hFFFF),
    .yodd_i      (1'b0),
    .pclk_o      (cam_pclk),
    .href_o      (cam_href),
    .vsync_o     (cam_vsync),
    .d_o         (cam_d),
    .frame_o     (cam_frame),
    .pix_i       (cam_pix),
    .pix_x_o     (cam_px),
    .pix_y_o     (cam_py)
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
    .HeaterMask     ( HeaterM[PwmW-1:0]   ),
    .BedHeaterMask  ( BedM[PwmW-1:0]      ),
    .ChamberHeaterMask ( ChamberM[PwmW-1:0] ),
    .XadcAuxMask    ( AuxM                ),
    .GpoWidth       ( 16                  ),
    .PwmWidth       ( PwmW                ),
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
    .gp_i      (gp_in),
    .gp_o      (gp_out),
    .pwm_o     (pwm),
    .spi_rx_i  (spi_miso),
    .spi_tx_o  (spi_loop),
    .spi_sck_o (spi_sck),
    .spi_cs_no (spi_cs_n),
    .i2c_scl_i   (i2c_scl),
    .i2c_scl_oe_o(i2c_scl_oe),
    .i2c_sda_i   (i2c_sda),
    .i2c_sda_oe_o(i2c_sda_oe),
    .motion_step_o   (motion_step),
    .motion_dir_o    (motion_dir),
    .motion_en_o     (motion_en),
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

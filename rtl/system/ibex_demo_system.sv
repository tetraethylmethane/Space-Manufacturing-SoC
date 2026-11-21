// Copyright lowRISC contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The Ibex demo system, which instantiates and connects the following blocks:
// - Memory bus.
// - Ibex top module.
// - RAM memory to contain code and data.
// - GPIO driving logic.
// - UART for serial communication.
// - Timer.
// - Debug module.
// - SPI for driving LCD screen.
// - I2C controller for sensors.
// - XADC: die temperature, supply voltages and auxiliary analogue inputs.
// - Step/direction motion generator for four stepper axes.
// - Heater watchdog: heater PWM channels are on only while firmware kicks it.
// - QSPI weight streamer: reads model weights from the configuration flash.
// - Camera capture (OV7670) and its greyscale frame buffer.
// - Thermal interlock: heaters off in hardware when a reading leaves its window.
// - System watchdog: resets the SoC when firmware stops, or on a major alert.
// - Error counters: alerts, bus errors and protection events.
module ibex_demo_system #(
  parameter int                 GpiWidth       = 8,
  parameter int                 GpoWidth       = 16,
  parameter int                 PwmWidth       = 12,
  parameter int unsigned        ClockFrequency = 50_000_000,
  parameter int unsigned        BaudRate       = 115_200,
  parameter ibex_pkg::regfile_e RegFile        = ibex_pkg::RegFileFPGA,
  parameter                     SRAMInitFile   = "",
  // XADC auxiliary channels to sample (bit n = VAUXn); the board top level
  // wires the matching analogue pins to xadc_vaux*_i.
  parameter logic [15:0]        XadcAuxMask    = 16'h0000,
  // PWM channels that drive heaters. They are held low unless the watchdog
  // is enabled and has not expired.
  parameter logic [PwmWidth-1:0] HeaterMask    = '0,
  // PWM channels of the bed and chamber heaters, guarded by the thermal
  // interlock with the bed (VAUX0) and chamber (VAUX8) thermistors. The die
  // temperature guards every channel in HeaterMask.
  parameter logic [PwmWidth-1:0] BedHeaterMask     = '0,
  parameter logic [PwmWidth-1:0] ChamberHeaterMask = '0,
  // Ibex security hardening: dual-core lockstep, register file ECC, bus
  // integrity, hardened PC and shadow CSRs (the hardened builds).
  parameter bit                  SecureIbex    = 1'b0,
  // Reset values of the system watchdog timeout and the interlock's stale
  // limit, in clocks (2 s and 100 ms at 50 MHz).
  parameter logic [31:0]        SysWdtTimeout  = 32'd100_000_000,
  parameter logic [31:0]        TguardStale    = 32'd5_000_000,
  // RAM size and base. The FPGA builds keep the defaults (code and data share
  // the IRAM window for now); the compliance simulation (sim_riscof) uses a
  // larger RAM elsewhere because some tests exceed 128 KiB.
  parameter logic [31:0]        MemSize        = 128 * 1024,
  parameter logic [31:0]        MemStart       = soc_pkg::IRAM_BASE
) (
  input  logic clk_sys_i,
  input  logic rst_sys_ni,

  input  logic [GpiWidth-1:0] gp_i,
  output logic [GpoWidth-1:0] gp_o,
  output logic [PwmWidth-1:0] pwm_o,
  input  logic                uart_rx_i,
  output logic                uart_tx_o,
  input  logic                spi_rx_i,
  output logic                spi_tx_o,
  output logic                spi_sck_o,
  output logic [3:0]          spi_cs_no,
  // I2C, open drain: *_oe_o high pulls the line low.
  input  logic                i2c_scl_i,
  output logic                i2c_scl_oe_o,
  input  logic                i2c_sda_i,
  output logic                i2c_sda_oe_o,
  // Stepper drivers, one bit per axis (X, Y, Z, E).
  output logic [3:0]          motion_step_o,
  output logic [3:0]          motion_dir_o,
  output logic [3:0]          motion_en_o,
  input  logic [3:0]          motion_endstop_i,
  // XADC auxiliary analogue inputs (0 to 1 V); only XadcAuxMask bits are used.
  input  logic [15:0]         xadc_vauxp_i,
  input  logic [15:0]         xadc_vauxn_i,
  // SPI flash for model weights. The board top level resolves the DQ lines
  // and routes SCK to the configuration clock pin.
  output logic                qspi_sck_o,
  output logic                qspi_cs_no,
  output logic [3:0]          qspi_dq_o,
  output logic [3:0]          qspi_dq_oe_o,
  input  logic [3:0]          qspi_dq_i,
  // OV7670 camera, parallel side (SCCB is on the I2C bus).
  output logic                cam_xclk_o,
  input  logic                cam_pclk_i,
  input  logic                cam_href_i,
  input  logic                cam_vsync_i,
  input  logic [7:0]          cam_d_i,

  input  logic        tck_i,    // JTAG test clock pad
  input  logic        tms_i,    // JTAG test mode select pad
  input  logic        trst_ni,  // JTAG test reset pad
  input  logic        td_i,     // JTAG test data input pad
  output logic        td_o      // JTAG test data output pad
);
  // Addresses come from soc_pkg, the frozen memory map.
  localparam logic [31:0] MEM_SIZE       = MemSize;
  localparam logic [31:0] MEM_START      = MemStart;
  localparam logic [31:0] MEM_MASK       = ~(MEM_SIZE-1);

  localparam logic [31:0] PERIPH_MASK    = ~(soc_pkg::PERIPH_SIZE-1);

  localparam logic [31:0] GPIO_START     = soc_pkg::GPIO_BASE;
  localparam logic [31:0] UART_START     = soc_pkg::UART_BASE;
  localparam logic [31:0] TIMER_START    = soc_pkg::TIMER_BASE;
  localparam logic [31:0] PWM_START      = soc_pkg::PWM_BASE;
  localparam logic [31:0] SPI_START      = soc_pkg::SPI_BASE;
  localparam logic [31:0] I2C_START      = soc_pkg::I2C_BASE;
  localparam logic [31:0] XADC_START     = soc_pkg::XADC_BASE;
  localparam logic [31:0] MOTION_START   = soc_pkg::MOTION_BASE;
  localparam logic [31:0] WDOG_START     = soc_pkg::WDOG_BASE;
  localparam logic [31:0] QSPI_START     = soc_pkg::QSPI_BASE;
  localparam logic [31:0] CAM_START      = soc_pkg::CAMERA_BASE;
  localparam logic [31:0] FBUF_START     = soc_pkg::FBUF_BASE;
  localparam logic [31:0] FBUF_MASK      = ~(soc_pkg::FBUF_SIZE-1);
  localparam logic [31:0] SIM_CTRL_START = soc_pkg::SIM_CTRL_BASE;
  localparam logic [31:0] FDIR_START     = soc_pkg::FDIR_BASE;
  localparam logic [31:0] TGUARD_START   = soc_pkg::TGUARD_BASE;
  localparam logic [31:0] SYSWDT_START   = soc_pkg::SYSWDT_BASE;

  localparam logic [31:0] DEBUG_START    = soc_pkg::DEBUG_BASE;
  localparam logic [31:0] DEBUG_MASK     = ~(soc_pkg::DEBUG_SIZE-1);

  localparam int PwmCtrSize = 8;

  // Debug functionality is optional.
  localparam bit DBG = 1;
  localparam int unsigned DbgHwBreakNum = (DBG == 1) ?    2 :    0;
  localparam bit          DbgTriggerEn  = (DBG == 1) ? 1'b1 : 1'b0;

  typedef enum int {
    CoreD,
    DbgHost
  } bus_host_e;

  typedef enum int {
    Ram,
    Gpio,
    Pwm,
    Uart,
    Timer,
    Spi,
    I2c,
    Xadc,
    Motion,
    Wdog,
    Qspi,
    Cam,
    Fbuf,
    Fdir,
    Tguard,
    SysWdt,
    SimCtrl,
    DbgDev
  } bus_device_e;

  localparam int NrDevices = DBG ? 18 : 17;
  localparam int NrHosts   = DBG ? 2 : 1;

  // Interrupts.
  logic timer_irq;
  logic uart_irq;

  // Host signals.
  logic        host_req      [NrHosts];
  logic        host_gnt      [NrHosts];
  logic [31:0] host_addr     [NrHosts];
  logic        host_we       [NrHosts];
  logic [ 3:0] host_be       [NrHosts];
  logic [31:0] host_wdata    [NrHosts];
  logic        host_rvalid   [NrHosts];
  logic [31:0] host_rdata    [NrHosts];
  logic        host_err      [NrHosts];

  // Device signals.
  logic        device_req    [NrDevices];
  logic [31:0] device_addr   [NrDevices];
  logic        device_we     [NrDevices];
  logic [ 3:0] device_be     [NrDevices];
  logic [31:0] device_wdata  [NrDevices];
  logic        device_rvalid [NrDevices];
  logic [31:0] device_rdata  [NrDevices];
  logic        device_err    [NrDevices];

  // Instruction fetch signals.
  logic        core_instr_req;
  logic        core_instr_gnt;
  logic        core_instr_rvalid;
  logic [31:0] core_instr_addr;
  logic [31:0] core_instr_rdata;
  logic        core_instr_sel_dbg;

  logic        mem_instr_req;
  logic [31:0] mem_instr_rdata;
  logic        dbg_instr_req;

  logic        dbg_device_req;
  logic [31:0] dbg_device_addr;
  logic        dbg_device_we;
  logic [ 3:0] dbg_device_be;
  logic [31:0] dbg_device_wdata;
  logic        dbg_device_rvalid;
  logic [31:0] dbg_device_rdata;

  // Internally generated resets cause IMPERFECTSCH warnings
  /* verilator lint_off IMPERFECTSCH */
  logic rst_core_n;
  logic ndmreset_req;
  // SoC reset: power-on reset or a system watchdog reset. Only the debug
  // module, the system watchdog and the error counters stay on rst_sys_ni.
  logic rst_soc_n, syswdt_rst_n;
  assign rst_soc_n = rst_sys_ni & syswdt_rst_n;
  logic dm_debug_req;

  // Device address mapping.
  logic [31:0] cfg_device_addr_base [NrDevices];
  logic [31:0] cfg_device_addr_mask [NrDevices];

  assign cfg_device_addr_base[Ram]     = MEM_START;
  assign cfg_device_addr_mask[Ram]     = MEM_MASK;
  assign cfg_device_addr_base[Gpio]    = GPIO_START;
  assign cfg_device_addr_mask[Gpio]    = PERIPH_MASK;
  assign cfg_device_addr_base[Pwm]     = PWM_START;
  assign cfg_device_addr_mask[Pwm]     = PERIPH_MASK;
  assign cfg_device_addr_base[Uart]    = UART_START;
  assign cfg_device_addr_mask[Uart]    = PERIPH_MASK;
  assign cfg_device_addr_base[Timer]   = TIMER_START;
  assign cfg_device_addr_mask[Timer]   = PERIPH_MASK;
  assign cfg_device_addr_base[Spi]     = SPI_START;
  assign cfg_device_addr_mask[Spi]     = PERIPH_MASK;
  assign cfg_device_addr_base[I2c]     = I2C_START;
  assign cfg_device_addr_mask[I2c]     = PERIPH_MASK;
  assign cfg_device_addr_base[Xadc]    = XADC_START;
  assign cfg_device_addr_mask[Xadc]    = PERIPH_MASK;
  assign cfg_device_addr_base[Motion]  = MOTION_START;
  assign cfg_device_addr_mask[Motion]  = PERIPH_MASK;
  assign cfg_device_addr_base[Wdog]    = WDOG_START;
  assign cfg_device_addr_mask[Wdog]    = PERIPH_MASK;
  assign cfg_device_addr_base[Qspi]    = QSPI_START;
  assign cfg_device_addr_mask[Qspi]    = PERIPH_MASK;
  assign cfg_device_addr_base[Cam]     = CAM_START;
  assign cfg_device_addr_mask[Cam]     = PERIPH_MASK;
  assign cfg_device_addr_base[Fbuf]    = FBUF_START;
  assign cfg_device_addr_mask[Fbuf]    = FBUF_MASK;
  assign cfg_device_addr_base[Fdir]    = FDIR_START;
  assign cfg_device_addr_mask[Fdir]    = PERIPH_MASK;
  assign cfg_device_addr_base[Tguard]  = TGUARD_START;
  assign cfg_device_addr_mask[Tguard]  = PERIPH_MASK;
  assign cfg_device_addr_base[SysWdt]  = SYSWDT_START;
  assign cfg_device_addr_mask[SysWdt]  = PERIPH_MASK;
  assign cfg_device_addr_base[SimCtrl] = SIM_CTRL_START;
  assign cfg_device_addr_mask[SimCtrl] = PERIPH_MASK;

  if (DBG) begin : g_dbg_device_cfg
    assign cfg_device_addr_base[DbgDev] = DEBUG_START;
    assign cfg_device_addr_mask[DbgDev] = DEBUG_MASK;
    assign device_err[DbgDev] = 1'b0;
  end

  // Tie-off unused error signals.
  assign device_err[Ram]     = 1'b0;
  assign device_err[Gpio]    = 1'b0;
  assign device_err[Pwm]     = 1'b0;
  assign device_err[Uart]    = 1'b0;
  assign device_err[Spi]     = 1'b0;
  assign device_err[I2c]     = 1'b0;
  assign device_err[Xadc]    = 1'b0;
  assign device_err[Motion]  = 1'b0;
  assign device_err[Wdog]    = 1'b0;
  assign device_err[Qspi]    = 1'b0;
  assign device_err[Cam]     = 1'b0;
  assign device_err[Fdir]    = 1'b0;
  assign device_err[Tguard]  = 1'b0;
  assign device_err[SysWdt]  = 1'b0;
  assign device_err[SimCtrl] = 1'b0;

  bus #(
    .NrDevices    ( NrDevices ),
    .NrHosts      ( NrHosts   ),
    .DataWidth    ( 32        ),
    .AddressWidth ( 32        )
  ) u_bus (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .host_req_i   (host_req     ),
    .host_gnt_o   (host_gnt     ),
    .host_addr_i  (host_addr    ),
    .host_we_i    (host_we      ),
    .host_be_i    (host_be      ),
    .host_wdata_i (host_wdata   ),
    .host_rvalid_o(host_rvalid  ),
    .host_rdata_o (host_rdata   ),
    .host_err_o   (host_err     ),

    .device_req_o   (device_req   ),
    .device_addr_o  (device_addr  ),
    .device_we_o    (device_we    ),
    .device_be_o    (device_be    ),
    .device_wdata_o (device_wdata ),
    .device_rvalid_i(device_rvalid),
    .device_rdata_i (device_rdata ),
    .device_err_i   (device_err   ),

    .cfg_device_addr_base,
    .cfg_device_addr_mask
  );

  assign mem_instr_req =
      core_instr_req & ((core_instr_addr & cfg_device_addr_mask[Ram]) == cfg_device_addr_base[Ram]);

  assign dbg_instr_req =
      core_instr_req & ((core_instr_addr & cfg_device_addr_mask[DbgDev]) == cfg_device_addr_base[DbgDev]);

  assign core_instr_gnt = mem_instr_req | (dbg_instr_req & ~device_req[DbgDev]);

  always @(posedge clk_sys_i or negedge rst_soc_n) begin
    if (!rst_soc_n) begin
      core_instr_rvalid  <= 1'b0;
      core_instr_sel_dbg <= 1'b0;
    end else begin
      core_instr_rvalid  <= core_instr_gnt;
      core_instr_sel_dbg <= dbg_instr_req;
    end
  end

  assign core_instr_rdata = core_instr_sel_dbg ? dbg_device_rdata : mem_instr_rdata;

  assign rst_core_n = rst_soc_n & ~ndmreset_req;

  // With SecureIbex the core checks integrity bits on every read. Nothing
  // on the bus stores them yet, so they are generated here, at the core's
  // edge; they protect the core's own path, not the memories.
  logic [6:0] instr_rdata_intg, data_rdata_intg;
  logic       alert_minor, alert_major_internal, alert_major_bus;
  if (SecureIbex) begin : g_intg
    logic [38:0] instr_cw, data_cw;
    prim_secded_inv_39_32_enc u_instr_intg (.data_i(core_instr_rdata), .data_o(instr_cw));
    prim_secded_inv_39_32_enc u_data_intg  (.data_i(host_rdata[CoreD]), .data_o(data_cw));
    assign instr_rdata_intg = instr_cw[38:32];
    assign data_rdata_intg  = data_cw[38:32];
    logic unused_cw;
    assign unused_cw = ^{instr_cw[31:0], data_cw[31:0]};
  end else begin : g_no_intg
    assign instr_rdata_intg = '0;
    assign data_rdata_intg  = '0;
  end

  ibex_top #(
    .SecureIbex      ( SecureIbex                              ),
    .RegFile         ( RegFile                                 ),
    .MHPMCounterNum  ( 10                                      ),
    .RV32M           ( ibex_pkg::RV32MFast                     ),
    .RV32B           ( ibex_pkg::RV32BNone                     ),
    .DbgTriggerEn    ( DbgTriggerEn                            ),
    .DbgHwBreakNum   ( DbgHwBreakNum                           ),
    .DmHaltAddr      ( DEBUG_START + dm::HaltAddress[31:0]     ),
    .DmExceptionAddr ( DEBUG_START + dm::ExceptionAddress[31:0])
  ) u_top (
    .clk_i (clk_sys_i),
    .rst_ni(rst_core_n),

    .test_en_i  ('b0),
    .scan_rst_ni(1'b1),
    .ram_cfg_i  ('b0),

    .hart_id_i  (32'b0),
    // First instruction executed is at 0x0 + 0x80.
    .boot_addr_i(MEM_START),

    .instr_req_o       (core_instr_req),
    .instr_gnt_i       (core_instr_gnt),
    .instr_rvalid_i    (core_instr_rvalid),
    .instr_addr_o      (core_instr_addr),
    .instr_rdata_i     (core_instr_rdata),
    .instr_rdata_intg_i(instr_rdata_intg),
    .instr_err_i       ('0),

    .data_req_o       (host_req[CoreD]),
    .data_gnt_i       (host_gnt[CoreD]),
    .data_rvalid_i    (host_rvalid[CoreD]),
    .data_we_o        (host_we[CoreD]),
    .data_be_o        (host_be[CoreD]),
    .data_addr_o      (host_addr[CoreD]),
    .data_wdata_o     (host_wdata[CoreD]),
    .data_wdata_intg_o(),
    .data_rdata_i     (host_rdata[CoreD]),
    .data_rdata_intg_i(data_rdata_intg),
    .data_err_i       (host_err[CoreD]),

    .irq_software_i(1'b0),
    .irq_timer_i   (timer_irq),
    .irq_external_i(1'b0),
    .irq_fast_i    ({14'b0, uart_irq}),
    .irq_nm_i      (1'b0),

    .scramble_key_valid_i('0),
    .scramble_key_i      ('0),
    .scramble_nonce_i    ('0),
    .scramble_req_o      (),

    .debug_req_i        (dm_debug_req),
    .crash_dump_o       (),
    .double_fault_seen_o(),

    .fetch_enable_i        (ibex_pkg::IbexMuBiOn),  // multi-bit when SecureIbex
    .alert_minor_o         (alert_minor),
    .alert_major_internal_o(alert_major_internal),
    .alert_major_bus_o     (alert_major_bus),
    .core_sleep_o          ()
  );

  ram_2p #(
      .Depth       ( MEM_SIZE / 4 ),
      .MemInitFile ( SRAMInitFile )
  ) u_ram (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .a_req_i   (device_req[Ram]),
    .a_we_i    (device_we[Ram]),
    .a_be_i    (device_be[Ram]),
    .a_addr_i  (device_addr[Ram]),
    .a_wdata_i (device_wdata[Ram]),
    .a_rvalid_o(device_rvalid[Ram]),
    .a_rdata_o (device_rdata[Ram]),

    .b_req_i   (mem_instr_req),
    .b_we_i    (1'b0),
    .b_be_i    (4'b0),
    .b_addr_i  (core_instr_addr),
    .b_wdata_i (32'b0),
    .b_rvalid_o(),
    .b_rdata_o (mem_instr_rdata)
  );

  gpio #(
    .GpiWidth ( GpiWidth ),
    .GpoWidth ( GpoWidth )
  ) u_gpio (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[Gpio]),
    .device_addr_i  (device_addr[Gpio]),
    .device_we_i    (device_we[Gpio]),
    .device_be_i    (device_be[Gpio]),
    .device_wdata_i (device_wdata[Gpio]),
    .device_rvalid_o(device_rvalid[Gpio]),
    .device_rdata_o (device_rdata[Gpio]),

    .gp_i,
    .gp_o
  );

  logic                heater_en, wdog_expired;
  logic        xadc_den, xadc_drdy;
  logic [6:0]  xadc_daddr;
  logic [15:0] xadc_do;
  logic [PwmWidth-1:0] pwm_raw;

  pwm_wrapper #(
    .PwmWidth     ( PwmWidth   ),
    .PwmCtrSize   ( PwmCtrSize ),
    .BusAddrWidth ( 32         )
  ) u_pwm (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[Pwm]),
    .device_addr_i  (device_addr[Pwm]),
    .device_we_i    (device_we[Pwm]),
    .device_be_i    (device_be[Pwm]),
    .device_wdata_i (device_wdata[Pwm]),
    .device_rvalid_o(device_rvalid[Pwm]),
    .device_rdata_o (device_rdata[Pwm]),

    .pwm_o          (pwm_raw)
  );

  // Heater channels pass only while the watchdog and the thermal interlock
  // both allow it.
  logic [PwmWidth-1:0] tguard_allow;
  assign pwm_o = pwm_raw & ~(HeaterMask & {PwmWidth{~heater_en}}) & tguard_allow;

  watchdog u_wdog (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[Wdog]),
    .device_addr_i  (device_addr[Wdog]),
    .device_we_i    (device_we[Wdog]),
    .device_be_i    (device_be[Wdog]),
    .device_wdata_i (device_wdata[Wdog]),
    .device_rvalid_o(device_rvalid[Wdog]),
    .device_rdata_o (device_rdata[Wdog]),

    .heater_en_o(heater_en),
    .expired_o  (wdog_expired)
  );

  // The interlock listens to the XADC reads of xadc_host: the address of the
  // read in flight, and the result when it arrives.
  logic [6:0] xadc_raddr_q;
  logic       tguard_trip;
  always_ff @(posedge clk_sys_i or negedge rst_soc_n) begin
    if (!rst_soc_n)    xadc_raddr_q <= '0;
    else if (xadc_den) xadc_raddr_q <= xadc_daddr;
  end

  // Windows in raw 12-bit codes. Thermistor channels: anything away from the
  // rails, until firmware sets real limits. Die: -40 to 85 C.
  thermal_guard #(
    .Channels    (3),
    .PwmWidth    (PwmWidth),
    .ChanAddr    ({7'h00, 7'h18, 7'h10}),
    .ChanMask    ({HeaterMask, ChamberHeaterMask, BedHeaterMask}),
    .ChanLo      ({12'd1895, 12'd64, 12'd64}),
    .ChanHi      ({12'd2911, 12'd4031, 12'd4031}),
    .DefaultStale(TguardStale)
  ) u_tguard (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[Tguard]),
    .device_addr_i  (device_addr[Tguard]),
    .device_we_i    (device_we[Tguard]),
    .device_be_i    (device_be[Tguard]),
    .device_wdata_i (device_wdata[Tguard]),
    .device_rvalid_o(device_rvalid[Tguard]),
    .device_rdata_o (device_rdata[Tguard]),

    .sample_valid_i(xadc_drdy),
    .sample_addr_i (xadc_raddr_q),
    .sample_data_i (xadc_do),

    .allow_o(tguard_allow),
    .trip_o (tguard_trip)
  );

  logic syswdt_reset;

  sys_wdt #(
    .DefaultTimeout(SysWdtTimeout)
  ) u_syswdt (
    .clk_i (clk_sys_i),
    .rst_ni(rst_sys_ni),

    .device_req_i   (device_req[SysWdt]),
    .device_addr_i  (device_addr[SysWdt]),
    .device_we_i    (device_we[SysWdt]),
    .device_be_i    (device_be[SysWdt]),
    .device_wdata_i (device_wdata[SysWdt]),
    .device_rvalid_o(device_rvalid[SysWdt]),
    .device_rdata_o (device_rdata[SysWdt]),

    .fault_i(alert_major_internal | alert_major_bus),
    .rst_no (syswdt_rst_n),
    .reset_o(syswdt_reset)
  );

  logic core_bus_err;
  assign core_bus_err = host_rvalid[CoreD] & host_err[CoreD];

  err_counters #(
    .Events(8)
  ) u_errcnt (
    .clk_i (clk_sys_i),
    .rst_ni(rst_sys_ni),

    .device_req_i   (device_req[Fdir]),
    .device_addr_i  (device_addr[Fdir]),
    .device_we_i    (device_we[Fdir]),
    .device_be_i    (device_be[Fdir]),
    .device_wdata_i (device_wdata[Fdir]),
    .device_rvalid_o(device_rvalid[Fdir]),
    .device_rdata_o (device_rdata[Fdir]),

    .event_i({1'b0, syswdt_reset, tguard_trip, wdog_expired, core_bus_err,
              alert_major_bus, alert_major_internal, alert_minor})
  );

  qspi_stream u_qspi (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[Qspi]),
    .device_addr_i  (device_addr[Qspi]),
    .device_we_i    (device_we[Qspi]),
    .device_be_i    (device_be[Qspi]),
    .device_wdata_i (device_wdata[Qspi]),
    .device_rvalid_o(device_rvalid[Qspi]),
    .device_rdata_o (device_rdata[Qspi]),

    .sck_o  (qspi_sck_o),
    .cs_no  (qspi_cs_no),
    .dq_o   (qspi_dq_o),
    .dq_oe_o(qspi_dq_oe_o),
    .dq_i   (qspi_dq_i)
  );

  cam_capture u_cam (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[Cam]),
    .device_addr_i  (device_addr[Cam]),
    .device_we_i    (device_we[Cam]),
    .device_be_i    (device_be[Cam]),
    .device_wdata_i (device_wdata[Cam]),
    .device_rvalid_o(device_rvalid[Cam]),
    .device_rdata_o (device_rdata[Cam]),

    .fb_req_i   (device_req[Fbuf]),
    .fb_addr_i  (device_addr[Fbuf]),
    .fb_we_i    (device_we[Fbuf]),
    .fb_be_i    (device_be[Fbuf]),
    .fb_wdata_i (device_wdata[Fbuf]),
    .fb_rvalid_o(device_rvalid[Fbuf]),
    .fb_rdata_o (device_rdata[Fbuf]),
    .fb_err_o   (device_err[Fbuf]),

    .xclk_o (cam_xclk_o),
    .pclk_i (cam_pclk_i),
    .href_i (cam_href_i),
    .vsync_i(cam_vsync_i),
    .d_i    (cam_d_i)
  );

  uart #(
    .ClockFrequency ( ClockFrequency ),
    .BaudRate       ( BaudRate       )
  ) u_uart (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[Uart]),
    .device_addr_i  (device_addr[Uart]),
    .device_we_i    (device_we[Uart]),
    .device_be_i    (device_be[Uart]),
    .device_wdata_i (device_wdata[Uart]),
    .device_rvalid_o(device_rvalid[Uart]),
    .device_rdata_o (device_rdata[Uart]),

    .uart_rx_i,
    .uart_irq_o     (uart_irq),
    .uart_tx_o
  );

  spi_top #(
    .ClockFrequency ( ClockFrequency ),
    .CPOL           ( 0          ),
    .CPHA           ( 0          )  // mode 0, the mode the block test covers
  ) u_spi (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[Spi]),
    .device_addr_i  (device_addr[Spi]),
    .device_we_i    (device_we[Spi]),
    .device_be_i    (device_be[Spi]),
    .device_wdata_i (device_wdata[Spi]),
    .device_rvalid_o(device_rvalid[Spi]),
    .device_rdata_o (device_rdata[Spi]),

    .spi_rx_i(spi_rx_i), // Data received from SPI device.
    .spi_tx_o(spi_tx_o), // Data transmitted to SPI device.
    .sck_o   (spi_sck_o), // Serial clock pin.
    .cs_no   (spi_cs_no), // Chip selects, set by software.

    .byte_data_o() // Unused.
  );

  i2c_host u_i2c (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[I2c]),
    .device_addr_i  (device_addr[I2c]),
    .device_we_i    (device_we[I2c]),
    .device_be_i    (device_be[I2c]),
    .device_wdata_i (device_wdata[I2c]),
    .device_rvalid_o(device_rvalid[I2c]),
    .device_rdata_o (device_rdata[I2c]),

    .scl_i   (i2c_scl_i),
    .scl_oe_o(i2c_scl_oe_o),
    .sda_i   (i2c_sda_i),
    .sda_oe_o(i2c_sda_oe_o)
  );

  motion u_motion (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[Motion]),
    .device_addr_i  (device_addr[Motion]),
    .device_we_i    (device_we[Motion]),
    .device_be_i    (device_be[Motion]),
    .device_wdata_i (device_wdata[Motion]),
    .device_rvalid_o(device_rvalid[Motion]),
    .device_rdata_o (device_rdata[Motion]),

    .step_o   (motion_step_o),
    .dir_o    (motion_dir_o),
    .en_o     (motion_en_o),
    .endstop_i(motion_endstop_i)
  );

  xadc_host #(
    .AuxMask(XadcAuxMask)
  ) u_xadc (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (device_req[Xadc]),
    .device_addr_i  (device_addr[Xadc]),
    .device_we_i    (device_we[Xadc]),
    .device_be_i    (device_be[Xadc]),
    .device_wdata_i (device_wdata[Xadc]),
    .device_rvalid_o(device_rvalid[Xadc]),
    .device_rdata_o (device_rdata[Xadc]),

    .drp_en_o  (xadc_den),
    .drp_addr_o(xadc_daddr),
    .drp_rdy_i (xadc_drdy),
    .drp_do_i  (xadc_do)
  );

  `ifdef VERILATOR
    // No XADC in simulation: a model answers the DRP reads, and the analogue
    // inputs go nowhere.
    logic unused_vaux;
    assign unused_vaux = ^{xadc_vauxp_i, xadc_vauxn_i};
    xadc_model u_xadc_model (
      .clk_i  (clk_sys_i),
      .rst_ni (rst_soc_n),
      .den_i  (xadc_den),
      .daddr_i(xadc_daddr),
      .drdy_o (xadc_drdy),
      .do_o   (xadc_do)
    );
  `else
    // Continuous sequence over calibration, temperature, VCCINT, VCCAUX,
    // VP/VN and VCCBRAM, with all calibration corrections on. ADCCLK is DCLK/4
    // (12.5 MHz from 50 MHz). The over-temperature alarm stays enabled; the
    // other alarms have no thresholds set and are disabled. Bit positions are
    // those of the Vivado XADC wizard (xadc_wiz_v3_3).
    XADC #(
      .INIT_40(16'h0000),  // no averaging
      .INIT_41(16'h21FE),  // continuous sequence, CAL0-3, ALM0-3 off, OT on
      .INIT_42(16'h0400),  // DCLK divide by 4
      .INIT_48(16'h4F01),  // CAL, TEMP, VCCINT, VCCAUX, VP/VN, VCCBRAM
      .INIT_49(XadcAuxMask)  // auxiliary channels, unipolar
    ) u_xadc_prim (
      .DCLK        (clk_sys_i),
      .RESET       (~rst_soc_n),
      .DEN         (xadc_den),
      .DWE         (1'b0),
      .DADDR       (xadc_daddr),
      .DI          (16'h0),
      .DO          (xadc_do),
      .DRDY        (xadc_drdy),
      .VP          (1'b0),
      .VN          (1'b0),
      .VAUXP       (xadc_vauxp_i),
      .VAUXN       (xadc_vauxn_i),
      .CONVST      (1'b0),
      .CONVSTCLK   (1'b0),
      .ALM         (),
      .OT          (),
      .MUXADDR     (),
      .CHANNEL     (),
      .EOC         (),
      .EOS         (),
      .BUSY        (),
      .JTAGBUSY    (),
      .JTAGLOCKED  (),
      .JTAGMODIFIED()
    );
  `endif

  `ifdef VERILATOR
    simulator_ctrl #(
      .LogName ( "ibex_demo_system.log" )
    ) u_simulator_ctrl (
      .clk_i (clk_sys_i),
      .rst_ni(rst_soc_n),

      .req_i   (device_req[SimCtrl]),
      .we_i    (device_we[SimCtrl]),
      .be_i    (device_be[SimCtrl]),
      .addr_i  (device_addr[SimCtrl]),
      .wdata_i (device_wdata[SimCtrl]),
      .rvalid_o(device_rvalid[SimCtrl]),
      .rdata_o (device_rdata[SimCtrl])
    );
  `endif

  timer #(
    .DataWidth    ( 32 ),
    .AddressWidth ( 32 )
  ) u_timer (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .timer_req_i   (device_req[Timer]),
    .timer_we_i    (device_we[Timer]),
    .timer_be_i    (device_be[Timer]),
    .timer_addr_i  (device_addr[Timer]),
    .timer_wdata_i (device_wdata[Timer]),
    .timer_rvalid_o(device_rvalid[Timer]),
    .timer_rdata_o (device_rdata[Timer]),
    .timer_err_o   (device_err[Timer]),
    .timer_intr_o  (timer_irq)
  );

  assign dbg_device_req        = device_req[DbgDev] | dbg_instr_req;
  assign dbg_device_we         = device_req[DbgDev] & device_we[DbgDev];
  assign dbg_device_addr       = device_req[DbgDev] ? device_addr[DbgDev] : core_instr_addr;
  assign dbg_device_be         = device_be[DbgDev];
  assign dbg_device_wdata      = device_wdata[DbgDev];
  assign device_rvalid[DbgDev] = dbg_device_rvalid;
  assign device_rdata[DbgDev]  = dbg_device_rdata;

  always @(posedge clk_sys_i or negedge rst_sys_ni) begin
    if (!rst_sys_ni) begin
      dbg_device_rvalid <= 1'b0;
    end else begin
      dbg_device_rvalid <= device_req[DbgDev];
    end
  end

  if (DBG) begin : gen_dm_top
    dm_top #(
      .NrHarts      ( 1                              ),
      .IdcodeValue  ( jtag_id_pkg::RV_DM_JTAG_IDCODE )
    ) u_dm_top (
      .clk_i        (clk_sys_i),
      .rst_ni       (rst_sys_ni),
      .testmode_i   (1'b0),
      .ndmreset_o   (ndmreset_req),
      .dmactive_o   (),
      .debug_req_o  (dm_debug_req),
      .unavailable_i(1'b0),

      // Bus device with debug memory (for execution-based debug).
      .device_req_i  (dbg_device_req),
      .device_we_i   (dbg_device_we),
      .device_addr_i (dbg_device_addr),
      .device_be_i   (dbg_device_be),
      .device_wdata_i(dbg_device_wdata),
      .device_rdata_o(dbg_device_rdata),

      // Bus host (for system bus accesses, SBA).
      .host_req_o    (host_req[DbgHost]),
      .host_add_o    (host_addr[DbgHost]),
      .host_we_o     (host_we[DbgHost]),
      .host_wdata_o  (host_wdata[DbgHost]),
      .host_be_o     (host_be[DbgHost]),
      .host_gnt_i    (host_gnt[DbgHost]),
      .host_r_valid_i(host_rvalid[DbgHost]),
      .host_r_rdata_i(host_rdata[DbgHost]),

      .tck_i,
      .tms_i,
      .trst_ni,
      .td_i,
      .td_o
    );
  end else begin : gen_no_dm
    assign dm_debug_req = 1'b0;
    assign ndmreset_req = 1'b0;
  end

  `ifdef VERILATOR

    export "DPI-C" function mhpmcounter_num;

    function automatic int unsigned mhpmcounter_num();
      return u_top.u_ibex_core.cs_registers_i.MHPMCounterNum;
    endfunction

    export "DPI-C" function mhpmcounter_get;

    function automatic longint unsigned mhpmcounter_get(int index);
      return u_top.u_ibex_core.cs_registers_i.mhpmcounter[index];
    endfunction
  `endif
endmodule

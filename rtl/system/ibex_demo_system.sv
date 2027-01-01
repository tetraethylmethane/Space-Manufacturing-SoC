// Copyright lowRISC contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// The Ibex demo system, which instantiates and connects the following blocks:
// - Memory bus.
// - Ibex top module.
// - Instruction RAM (code and read-only data) and data RAM (48 KiB).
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
// - Both RAMs with SECDED ECC and a scrubber (hardened configurations).
// - Program reload from flash after a system watchdog reset.
// - Registers for the SEM controller (configuration memory scrubbing and
//   error injection), which the board top level provides.
// - The hardening configurations C0-C4 (HardenConfig): Ibex's hardening
//   features one at a time, and a triplicated core.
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
  // Hardening configuration, each adding to the one before (build guide,
  // Stage 6):
  //   0  baseline
  //   1  register file ECC; main RAM ECC and scrubber
  //   2  1 + hardened core (PC increment check, data-independent timing,
  //      multi-bit enables, response checks) and shadow CSRs, and voted
  //      state (tmr_reg) in the motion, PWM, heater watchdog, thermal
  //      interlock and system watchdog blocks
  //   3  2 + lockstep core and bus integrity bits
  //   4  2 + three cores voting (no lockstep); of the voted peripheral
  //      state only the safety blocks' (see C4SafetyTmr)
  parameter int unsigned        HardenConfig   = 0,
  // C4 only: vote the state of the safety blocks (heater watchdog, thermal
  // interlock, system watchdog), which turn the heaters off on their own.
  // Motion and PWM stay plain: with them voted as well C4 needs about 37,000
  // LUTs, more than the XC7S50's 32,600; with the safety blocks alone it
  // needs 28,379 and meets 35 MHz (1 Jan 2027). 0 gives plain peripherals.
  // dv/verilator/fault_inject.sv assumes the default.
  parameter bit                 C4SafetyTmr    = 1'b1,
  // Reset values of the timeouts, in clocks: heater watchdog 1 s, system
  // watchdog 2 s, interlock stale limit 100 ms, camera frame 2 s.
  parameter logic [31:0]        WdogTimeout    = 32'(ClockFrequency),
  parameter logic [31:0]        SysWdtTimeout  = 32'(2 * ClockFrequency),
  // How long a triplicated core may run with one core outvoted before the
  // system watchdog resets it back into step (100 ms).
  parameter logic [31:0]        TmrResync      = 32'(ClockFrequency / 10),
  parameter logic [31:0]        TguardStale    = 32'(ClockFrequency / 10),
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
  // SEM controller (rtl/fpga/sem_boolean.sv on the board; tied off in
  // simulation).
  input  logic [7:0]          sem_status_i,
  output logic                sem_inject_strobe_o,
  output logic [39:0]         sem_inject_address_o,
  input  logic [7:0]          sem_monitor_txdata_i,
  input  logic                sem_monitor_txwrite_i,
  output logic                sem_monitor_txfull_o,
  output logic [7:0]          sem_monitor_rxdata_o,
  input  logic                sem_monitor_rxread_i,
  output logic                sem_monitor_rxempty_o,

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
  localparam logic [31:0] SCRUB_START    = soc_pkg::SCRUB_BASE;
  localparam logic [31:0] RELOAD_START   = soc_pkg::RELOAD_BASE;
  localparam logic [31:0] SEM_START      = soc_pkg::SEM_BASE;
  localparam logic [31:0] DSCRUB_START   = soc_pkg::DSCRUB_BASE;
  localparam logic [31:0] DRAM_START     = soc_pkg::DRAM_BASE;
  localparam logic [31:0] DRAM_MASK      = ~(soc_pkg::DRAM_SIZE-1);
  localparam logic [31:0] DRAM_USED      = soc_pkg::DRAM_USED;

  localparam bit MemEcc        = HardenConfig >= 1;
  localparam bit CoreRfEcc     = HardenConfig >= 1;
  localparam bit CoreHardened  = HardenConfig >= 2;
  localparam bit CoreShadowCsr = HardenConfig >= 2;
  localparam bit CoreLockstep  = HardenConfig == 3;
  localparam bit CoreBusIntg   = HardenConfig == 3;
  localparam bit CoreTmr       = HardenConfig == 4;
  // Voted peripheral state: motion and PWM in C2 and C3; the safety blocks
  // (heater watchdog, thermal interlock, system watchdog) in C2, C3 and,
  // with C4SafetyTmr, C4.
  localparam bit PeriphTmr     = HardenConfig == 2 || HardenConfig == 3;
  localparam bit SafetyTmr     = PeriphTmr || (CoreTmr && C4SafetyTmr);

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
    Scrub,
    Reload,
    Sem,
    Dram,
    Dscrub,
    SimCtrl,
    DbgDev
  } bus_device_e;

  localparam int NrDevices = DBG ? 23 : 22;
  localparam int NrHosts   = DBG ? 2 : 1;

  // Interrupts.
  logic timer_irq;
  logic uart_irq;

  // Host signals. host_req_raw is what the hosts ask for; the bus sees it
  // only while bus_hold is low (the clock after a partial store to the ECC
  // RAM, its power-on pass, and a program reload), and a held host simply
  // gets its grant a clock later.
  logic        host_req_raw  [NrHosts];
  logic        host_req      [NrHosts];
  logic        bus_hold;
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
  assign cfg_device_addr_base[Scrub]   = SCRUB_START;
  assign cfg_device_addr_mask[Scrub]   = PERIPH_MASK;
  assign cfg_device_addr_base[Reload]  = RELOAD_START;
  assign cfg_device_addr_mask[Reload]  = PERIPH_MASK;
  assign cfg_device_addr_base[Sem]     = SEM_START;
  assign cfg_device_addr_mask[Sem]     = PERIPH_MASK;
  assign cfg_device_addr_base[Dram]    = DRAM_START;
  assign cfg_device_addr_mask[Dram]    = DRAM_MASK;
  assign cfg_device_addr_base[Dscrub]  = DSCRUB_START;
  assign cfg_device_addr_mask[Dscrub]  = PERIPH_MASK;
  assign cfg_device_addr_base[SimCtrl] = SIM_CTRL_START;
  assign cfg_device_addr_mask[SimCtrl] = PERIPH_MASK;

  if (DBG) begin : g_dbg_device_cfg
    assign cfg_device_addr_base[DbgDev] = DEBUG_START;
    assign cfg_device_addr_mask[DbgDev] = DEBUG_MASK;
    assign device_err[DbgDev] = 1'b0;
  end

  // Tie-off unused error signals.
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
  assign device_err[Scrub]   = 1'b0;
  assign device_err[Reload]  = 1'b0;
  assign device_err[Sem]     = 1'b0;
  assign device_err[Dscrub]  = 1'b0;
  assign device_err[SimCtrl] = 1'b0;

  for (genvar h = 0; h < NrHosts; h++) begin : g_host_hold
    assign host_req[h] = host_req_raw[h] & ~bus_hold;
  end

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

  // The core stays in reset during a reload, and does not fetch until the
  // RAM's power-on ECC pass is done. (Holding it in reset for the pass
  // instead would leave its reset without a falling edge in simulation.)
  logic ram_init_done, reload_busy;
  assign rst_core_n = rst_soc_n & ~ndmreset_req & ~reload_busy;

  // Integrity bits for the core's read data (configuration 3). Words from the
  // ECC RAM carry the check bits it stores, so the check runs from the RAM
  // cell to the core; anything else gets bits generated here.
  localparam int unsigned NCores = CoreTmr ? 3 : 1;
  logic [6:0]  instr_rdata_intg, data_rdata_intg, mem_instr_rintg, ram_a_rintg, dram_rintg;
  logic        core_instr_err, mem_instr_err, core_ram_q, core_dram_q;
  logic        alert_minor, alert_major_internal, alert_major_bus, tmr_mismatch;
  if (CoreBusIntg) begin : g_intg
    logic [38:0] instr_cw, data_cw;
    prim_secded_inv_39_32_enc u_instr_intg (.data_i(core_instr_rdata), .data_o(instr_cw));
    prim_secded_inv_39_32_enc u_data_intg  (.data_i(host_rdata[CoreD]), .data_o(data_cw));
    assign instr_rdata_intg = (MemEcc && !core_instr_sel_dbg) ? mem_instr_rintg : instr_cw[38:32];
    assign data_rdata_intg  = (MemEcc && core_ram_q)  ? ram_a_rintg :
                              (MemEcc && core_dram_q) ? dram_rintg  : data_cw[38:32];
    logic unused_cw;
    assign unused_cw = ^{instr_cw[31:0], data_cw[31:0]};
  end else begin : g_no_intg
    assign instr_rdata_intg = '0;
    assign data_rdata_intg  = '0;
    logic unused_intg;
    assign unused_intg = ^{mem_instr_rintg, ram_a_rintg, dram_rintg, core_ram_q, core_dram_q};
  end

  // The response the core is waiting for comes from the RAM or from the
  // populated part of the data RAM (an access beyond it gets an error
  // response with bits generated here).
  always_ff @(posedge clk_sys_i or negedge rst_soc_n) begin
    if (!rst_soc_n) begin
      core_ram_q  <= 1'b0;
      core_dram_q <= 1'b0;
    end else if (host_req[CoreD] && host_gnt[CoreD]) begin
      core_ram_q  <= (host_addr[CoreD] & MEM_MASK) == MEM_START;
      core_dram_q <= (host_addr[CoreD] & DRAM_MASK) == DRAM_START &&
                     (host_addr[CoreD] & ~DRAM_MASK) < DRAM_USED;
    end
  end

  // An uncorrectable error on a fetch from the RAM is an instruction access
  // fault.
  assign core_instr_err = core_instr_rvalid && !core_instr_sel_dbg && mem_instr_err;

  // Outputs of each core; with one core they go straight out, with three
  // (configuration 4) each bit is the majority of the three.
  logic        core_instr_req_c   [NCores];
  logic [31:0] core_instr_addr_c  [NCores];
  logic        core_data_req      [NCores];
  logic        core_data_we       [NCores];
  logic [3:0]  core_data_be       [NCores];
  logic [31:0] core_data_addr     [NCores];
  logic [31:0] core_data_wdata    [NCores];
  logic        core_alert_minor   [NCores];
  logic        core_alert_major_int [NCores];
  logic        core_alert_major_bus [NCores];

  ibex_top #(
    .HardenedCore    ( CoreHardened                            ),
    .ShadowCSR       ( CoreShadowCsr                           ),
    .LockstepEn      ( CoreLockstep                            ),
    .RegFileECCEn    ( CoreRfEcc                               ),
    .MemECCEn        ( CoreBusIntg                             ),
    .ClockGating     ( !CoreTmr                                ),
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

    .instr_req_o       (core_instr_req_c[0]),
    .instr_gnt_i       (core_instr_gnt),
    .instr_rvalid_i    (core_instr_rvalid),
    .instr_addr_o      (core_instr_addr_c[0]),
    .instr_rdata_i     (core_instr_rdata),
    .instr_rdata_intg_i(instr_rdata_intg),
    .instr_err_i       (core_instr_err),

    .data_req_o       (core_data_req[0]),
    .data_gnt_i       (host_gnt[CoreD]),
    .data_rvalid_i    (host_rvalid[CoreD]),
    .data_we_o        (core_data_we[0]),
    .data_be_o        (core_data_be[0]),
    .data_addr_o      (core_data_addr[0]),
    .data_wdata_o     (core_data_wdata[0]),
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

    .fetch_enable_i        (ram_init_done ? ibex_pkg::IbexMuBiOn : ibex_pkg::IbexMuBiOff),
    .alert_minor_o         (core_alert_minor[0]),
    .alert_major_internal_o(core_alert_major_int[0]),
    .alert_major_bus_o     (core_alert_major_bus[0]),
    .core_sleep_o          ()
  );

  if (CoreTmr) begin : g_tmr
    // Kept apart in synthesis, so the three copies stay three.
    (* dont_touch = "yes" *)
    ibex_top #(
      .HardenedCore    ( CoreHardened                            ),
      .ShadowCSR       ( CoreShadowCsr                           ),
      .LockstepEn      ( CoreLockstep                            ),
      .RegFileECCEn    ( CoreRfEcc                               ),
      .MemECCEn        ( CoreBusIntg                             ),
      .ClockGating     ( !CoreTmr                                ),
      .RegFile         ( RegFile                                 ),
      .MHPMCounterNum  ( 10                                      ),
      .RV32M           ( ibex_pkg::RV32MFast                     ),
      .RV32B           ( ibex_pkg::RV32BNone                     ),
      .DbgTriggerEn    ( DbgTriggerEn                            ),
      .DbgHwBreakNum   ( DbgHwBreakNum                           ),
      .DmHaltAddr      ( DEBUG_START + dm::HaltAddress[31:0]     ),
      .DmExceptionAddr ( DEBUG_START + dm::ExceptionAddress[31:0])
    ) u_top_b (
      .clk_i (clk_sys_i),
      .rst_ni(rst_core_n),
  
      .test_en_i  ('b0),
      .scan_rst_ni(1'b1),
      .ram_cfg_i  ('b0),
  
      .hart_id_i  (32'b0),
      // First instruction executed is at 0x0 + 0x80.
      .boot_addr_i(MEM_START),
  
      .instr_req_o       (core_instr_req_c[1]),
      .instr_gnt_i       (core_instr_gnt),
      .instr_rvalid_i    (core_instr_rvalid),
      .instr_addr_o      (core_instr_addr_c[1]),
      .instr_rdata_i     (core_instr_rdata),
      .instr_rdata_intg_i(instr_rdata_intg),
      .instr_err_i       (core_instr_err),
  
      .data_req_o       (core_data_req[1]),
      .data_gnt_i       (host_gnt[CoreD]),
      .data_rvalid_i    (host_rvalid[CoreD]),
      .data_we_o        (core_data_we[1]),
      .data_be_o        (core_data_be[1]),
      .data_addr_o      (core_data_addr[1]),
      .data_wdata_o     (core_data_wdata[1]),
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
  
      .fetch_enable_i        (ram_init_done ? ibex_pkg::IbexMuBiOn : ibex_pkg::IbexMuBiOff),
      .alert_minor_o         (core_alert_minor[1]),
      .alert_major_internal_o(core_alert_major_int[1]),
      .alert_major_bus_o     (core_alert_major_bus[1]),
      .core_sleep_o          ()
    );

    (* dont_touch = "yes" *)
    ibex_top #(
      .HardenedCore    ( CoreHardened                            ),
      .ShadowCSR       ( CoreShadowCsr                           ),
      .LockstepEn      ( CoreLockstep                            ),
      .RegFileECCEn    ( CoreRfEcc                               ),
      .MemECCEn        ( CoreBusIntg                             ),
      .ClockGating     ( !CoreTmr                                ),
      .RegFile         ( RegFile                                 ),
      .MHPMCounterNum  ( 10                                      ),
      .RV32M           ( ibex_pkg::RV32MFast                     ),
      .RV32B           ( ibex_pkg::RV32BNone                     ),
      .DbgTriggerEn    ( DbgTriggerEn                            ),
      .DbgHwBreakNum   ( DbgHwBreakNum                           ),
      .DmHaltAddr      ( DEBUG_START + dm::HaltAddress[31:0]     ),
      .DmExceptionAddr ( DEBUG_START + dm::ExceptionAddress[31:0])
    ) u_top_c (
      .clk_i (clk_sys_i),
      .rst_ni(rst_core_n),
  
      .test_en_i  ('b0),
      .scan_rst_ni(1'b1),
      .ram_cfg_i  ('b0),
  
      .hart_id_i  (32'b0),
      // First instruction executed is at 0x0 + 0x80.
      .boot_addr_i(MEM_START),
  
      .instr_req_o       (core_instr_req_c[2]),
      .instr_gnt_i       (core_instr_gnt),
      .instr_rvalid_i    (core_instr_rvalid),
      .instr_addr_o      (core_instr_addr_c[2]),
      .instr_rdata_i     (core_instr_rdata),
      .instr_rdata_intg_i(instr_rdata_intg),
      .instr_err_i       (core_instr_err),
  
      .data_req_o       (core_data_req[2]),
      .data_gnt_i       (host_gnt[CoreD]),
      .data_rvalid_i    (host_rvalid[CoreD]),
      .data_we_o        (core_data_we[2]),
      .data_be_o        (core_data_be[2]),
      .data_addr_o      (core_data_addr[2]),
      .data_wdata_o     (core_data_wdata[2]),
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
  
      .fetch_enable_i        (ram_init_done ? ibex_pkg::IbexMuBiOn : ibex_pkg::IbexMuBiOff),
      .alert_minor_o         (core_alert_minor[2]),
      .alert_major_internal_o(core_alert_major_int[2]),
      .alert_major_bus_o     (core_alert_major_bus[2]),
      .core_sleep_o          ()
    );

    function automatic logic [31:0] maj(logic [31:0] x, logic [31:0] y, logic [31:0] z);
      return (x & y) | (x & z) | (y & z);
    endfunction
    logic [105:0] out_a, out_b, out_c;
    assign out_a = {core_instr_req_c[0], core_instr_addr_c[0], core_data_req[0], core_data_we[0],
                    core_data_be[0], core_data_addr[0], core_data_wdata[0], core_alert_minor[0],
                    core_alert_major_int[0], core_alert_major_bus[0]};
    assign out_b = {core_instr_req_c[1], core_instr_addr_c[1], core_data_req[1], core_data_we[1],
                    core_data_be[1], core_data_addr[1], core_data_wdata[1], core_alert_minor[1],
                    core_alert_major_int[1], core_alert_major_bus[1]};
    assign out_c = {core_instr_req_c[2], core_instr_addr_c[2], core_data_req[2], core_data_we[2],
                    core_data_be[2], core_data_addr[2], core_data_wdata[2], core_alert_minor[2],
                    core_alert_major_int[2], core_alert_major_bus[2]};
    assign core_instr_req       = maj(32'(core_instr_req_c[0]), 32'(core_instr_req_c[1]), 32'(core_instr_req_c[2])) != 0;
    assign core_instr_addr      = maj(core_instr_addr_c[0], core_instr_addr_c[1], core_instr_addr_c[2]);
    assign host_req_raw[CoreD]  = maj(32'(core_data_req[0]), 32'(core_data_req[1]), 32'(core_data_req[2])) != 0;
    assign host_we[CoreD]       = maj(32'(core_data_we[0]), 32'(core_data_we[1]), 32'(core_data_we[2])) != 0;
    assign host_be[CoreD]       = 4'(maj(32'(core_data_be[0]), 32'(core_data_be[1]), 32'(core_data_be[2])));
    assign host_addr[CoreD]     = maj(core_data_addr[0], core_data_addr[1], core_data_addr[2]);
    assign host_wdata[CoreD]    = maj(core_data_wdata[0], core_data_wdata[1], core_data_wdata[2]);
    assign alert_minor          = maj(32'(core_alert_minor[0]), 32'(core_alert_minor[1]), 32'(core_alert_minor[2])) != 0;
    assign alert_major_internal = maj(32'(core_alert_major_int[0]), 32'(core_alert_major_int[1]), 32'(core_alert_major_int[2])) != 0;
    assign alert_major_bus      = maj(32'(core_alert_major_bus[0]), 32'(core_alert_major_bus[1]), 32'(core_alert_major_bus[2])) != 0;
    // A core that disagrees is outvoted; the error counters count it. The
    // cores are not brought back into step until the next reset.
    assign tmr_mismatch = out_a != out_b || out_a != out_c;
  end else begin : g_single
    assign core_instr_req       = core_instr_req_c[0];
    assign core_instr_addr      = core_instr_addr_c[0];
    assign host_req_raw[CoreD]  = core_data_req[0];
    assign host_we[CoreD]       = core_data_we[0];
    assign host_be[CoreD]       = core_data_be[0];
    assign host_addr[CoreD]     = core_data_addr[0];
    assign host_wdata[CoreD]    = core_data_wdata[0];
    assign alert_minor          = core_alert_minor[0];
    assign alert_major_internal = core_alert_major_int[0];
    assign alert_major_bus      = core_alert_major_bus[0];
    assign tmr_mismatch         = 1'b0;
  end

  // Main RAM. With MemEcc it stores check bits, corrects on the way out and
  // scrubs; during a reload the loader writes it instead of the bus.
  logic        ram_a_req, ram_a_we, ram_a_rvalid, ram_a_err, ram_hold, ecc_ce, ecc_ue;
  logic [3:0]  ram_a_be;
  logic [31:0] ram_a_addr, ram_a_wdata, ram_a_rdata;
  logic        ld_m_req;
  logic [31:0] ld_m_addr, ld_m_wdata;

  assign ram_a_req   = reload_busy ? ld_m_req   : device_req[Ram];
  assign ram_a_we    = reload_busy ? 1'b1       : device_we[Ram];
  assign ram_a_be    = reload_busy ? 4'hF       : device_be[Ram];
  assign ram_a_addr  = reload_busy ? ld_m_addr  : device_addr[Ram];
  assign ram_a_wdata = reload_busy ? ld_m_wdata : device_wdata[Ram];
  assign device_rvalid[Ram] = ram_a_rvalid && !reload_busy;
  assign device_rdata[Ram]  = ram_a_rdata;
  assign device_err[Ram]    = ram_a_err && !reload_busy;
  assign bus_hold = ram_hold | dram_hold | reload_busy;

  ram_ecc #(
    .Ecc        ( MemEcc       ),
    .Depth      ( MEM_SIZE / 4 ),
    .MemInitFile( SRAMInitFile )
  ) u_ram (
    .clk_i (clk_sys_i),
    .rst_ni(rst_sys_ni),

    .a_req_i    (ram_a_req),
    .a_we_i     (ram_a_we),
    .a_be_i     (ram_a_be),
    .a_addr_i   (ram_a_addr),
    .a_wdata_i  (ram_a_wdata),
    .a_rvalid_o (ram_a_rvalid),
    .a_rdata_o  (ram_a_rdata),
    .a_rintg_o  (ram_a_rintg),
    .a_err_o    (ram_a_err),
    .hold_o     (ram_hold),
    .init_done_o(ram_init_done),

    .b_req_i  (mem_instr_req),
    .b_addr_i (core_instr_addr),
    .b_rdata_o(mem_instr_rdata),
    .b_rintg_o(mem_instr_rintg),
    .b_err_o  (mem_instr_err),

    .reg_req_i   (device_req[Scrub]),
    .reg_addr_i  (device_addr[Scrub]),
    .reg_we_i    (device_we[Scrub]),
    .reg_be_i    (device_be[Scrub]),
    .reg_wdata_i (device_wdata[Scrub]),
    .reg_rvalid_o(device_rvalid[Scrub]),
    .reg_rdata_o (device_rdata[Scrub]),

    .ce_o(ecc_ce),
    .ue_o(ecc_ue)
  );

  // Data RAM: 48 KiB populated in its 128 KiB window, built as three banks of
  // 4K words so it takes 12 tiles (and 3 for check bits with MemEcc) rather
  // than those of a 64 KiB array. Same ECC and scrubber as the main RAM, with
  // its registers at DSCRUB_BASE; no fetch port. An access beyond the
  // populated part does not reach the RAM (it would alias) and gets an error
  // response, so the core takes a load or store access fault.
  logic        dram_req, dram_oob, dram_oob_q, dram_rvalid, dram_err, dram_hold;
  logic        dram_init_done, dram_ce, dram_ue;
  logic [31:0] dram_rdata;
  assign dram_oob = (device_addr[Dram] & ~DRAM_MASK) >= DRAM_USED;
  assign dram_req = device_req[Dram] && !dram_oob;

  always_ff @(posedge clk_sys_i or negedge rst_soc_n) begin
    if (!rst_soc_n) dram_oob_q <= 1'b0;
    else            dram_oob_q <= device_req[Dram] && dram_oob;
  end

  assign device_rvalid[Dram] = dram_rvalid || dram_oob_q;
  assign device_rdata[Dram]  = dram_oob_q ? '0 : dram_rdata;
  assign device_err[Dram]    = dram_err || dram_oob_q;

  ram_ecc #(
    .Ecc      ( MemEcc                ),
    .Depth    ( DRAM_USED / 4         ),
    .BankWords( 4096                  )
  ) u_dram (
    .clk_i (clk_sys_i),
    .rst_ni(rst_sys_ni),

    .a_req_i    (dram_req),
    .a_we_i     (device_we[Dram]),
    .a_be_i     (device_be[Dram]),
    .a_addr_i   (device_addr[Dram]),
    .a_wdata_i  (device_wdata[Dram]),
    .a_rvalid_o (dram_rvalid),
    .a_rdata_o  (dram_rdata),
    .a_rintg_o  (dram_rintg),
    .a_err_o    (dram_err),
    .hold_o     (dram_hold),
    .init_done_o(dram_init_done),

    .b_req_i  (1'b0),
    .b_addr_i ('0),
    .b_rdata_o(),
    .b_rintg_o(),
    .b_err_o  (),

    .reg_req_i   (device_req[Dscrub]),
    .reg_addr_i  (device_addr[Dscrub]),
    .reg_we_i    (device_we[Dscrub]),
    .reg_be_i    (device_be[Dscrub]),
    .reg_wdata_i (device_wdata[Dscrub]),
    .reg_rvalid_o(device_rvalid[Dscrub]),
    .reg_rdata_o (device_rdata[Dscrub]),

    .ce_o(dram_ce),
    .ue_o(dram_ue)
  );

  logic unused_dram;
  assign unused_dram = dram_init_done;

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
  // A voted copy of a peripheral's state disagreed (C2 and up), per block:
  // PWM, heater watchdog, thermal interlock, system watchdog, motion.
  logic [4:0]          periph_tmr_err;
  logic                periph_tmr_mismatch;
  assign periph_tmr_mismatch = |periph_tmr_err;

  pwm_wrapper #(
    .PwmWidth     ( PwmWidth   ),
    .PwmCtrSize   ( PwmCtrSize ),
    .BusAddrWidth ( 32         ),
    .Tmr          ( PeriphTmr  )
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

    .pwm_o          (pwm_raw),
    .tmr_err_o      (periph_tmr_err[0])
  );

  // Heater channels pass only while the watchdog and the thermal interlock
  // both allow it.
  logic [PwmWidth-1:0] tguard_allow;
  assign pwm_o = pwm_raw & ~(HeaterMask & {PwmWidth{~heater_en}}) & tguard_allow;

  watchdog #(
    .DefaultTimeout(WdogTimeout),
    .Tmr           (SafetyTmr)
  ) u_wdog (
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
    .expired_o  (wdog_expired),
    .tmr_err_o  (periph_tmr_err[1])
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
    .DefaultStale(TguardStale),
    .Tmr         (SafetyTmr)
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
    .trip_o (tguard_trip),
    .tmr_err_o(periph_tmr_err[2])
  );

  logic syswdt_reset;

  sys_wdt #(
    .DefaultTimeout(SysWdtTimeout),
    .DefaultResync (TmrResync),
    .Tmr           (SafetyTmr)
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
    .resync_i(tmr_mismatch),
    .pause_i(reload_busy),
    .rst_no (syswdt_rst_n),
    .reset_o(syswdt_reset),
    .tmr_err_o(periph_tmr_err[3])
  );

  logic core_bus_err;
  assign core_bus_err = host_rvalid[CoreD] & host_err[CoreD];

  // QSPI streamer: the loader drives its register port during a reload.
  logic        ld_q_req, ld_q_we, qspi_rvalid;
  logic [31:0] ld_q_addr, ld_q_wdata, qspi_rdata;
  logic        reload_loaded;

  img_loader #(
    .MemWords(MEM_SIZE / 4)
  ) u_reload (
    .clk_i     (clk_sys_i),
    .rst_ni    (rst_sys_ni),
    .soc_rst_ni(rst_soc_n),
    .reset_i   (syswdt_reset),
    .busy_o    (reload_busy),
    .loaded_o  (reload_loaded),

    .q_req_o   (ld_q_req),
    .q_we_o    (ld_q_we),
    .q_addr_o  (ld_q_addr),
    .q_wdata_o (ld_q_wdata),
    .q_rvalid_i(qspi_rvalid),
    .q_rdata_i (qspi_rdata),

    .m_req_o  (ld_m_req),
    .m_addr_o (ld_m_addr),
    .m_wdata_o(ld_m_wdata),

    .reg_req_i   (device_req[Reload]),
    .reg_addr_i  (device_addr[Reload]),
    .reg_we_i    (device_we[Reload]),
    .reg_be_i    (device_be[Reload]),
    .reg_wdata_i (device_wdata[Reload]),
    .reg_rvalid_o(device_rvalid[Reload]),
    .reg_rdata_o (device_rdata[Reload])
  );

  logic sem_correction, sem_uncorrectable;

  sem_if u_sem (
    .clk_i (clk_sys_i),
    .rst_ni(rst_sys_ni),

    .device_req_i   (device_req[Sem]),
    .device_addr_i  (device_addr[Sem]),
    .device_we_i    (device_we[Sem]),
    .device_be_i    (device_be[Sem]),
    .device_wdata_i (device_wdata[Sem]),
    .device_rvalid_o(device_rvalid[Sem]),
    .device_rdata_o (device_rdata[Sem]),

    .status_i         (sem_status_i),
    .inject_strobe_o  (sem_inject_strobe_o),
    .inject_address_o (sem_inject_address_o),
    .monitor_txdata_i (sem_monitor_txdata_i),
    .monitor_txwrite_i(sem_monitor_txwrite_i),
    .monitor_txfull_o (sem_monitor_txfull_o),
    .monitor_rxdata_o (sem_monitor_rxdata_o),
    .monitor_rxread_i (sem_monitor_rxread_i),
    .monitor_rxempty_o(sem_monitor_rxempty_o),
    .correction_o     (sem_correction),
    .uncorrectable_o  (sem_uncorrectable)
  );

  err_counters #(
    .Events(16),
    .Config(32'(HardenConfig))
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

    .event_i({periph_tmr_mismatch, dram_ue, dram_ce, sem_uncorrectable, sem_correction, reload_loaded, tmr_mismatch, ecc_ue, ecc_ce, syswdt_reset, tguard_trip,
              wdog_expired, core_bus_err, alert_major_bus, alert_major_internal, alert_minor})
  );

  qspi_stream u_qspi (
    .clk_i (clk_sys_i),
    .rst_ni(rst_soc_n),

    .device_req_i   (reload_busy ? ld_q_req   : device_req[Qspi]),
    .device_addr_i  (reload_busy ? ld_q_addr  : device_addr[Qspi]),
    .device_we_i    (reload_busy ? ld_q_we    : device_we[Qspi]),
    .device_be_i    (reload_busy ? 4'hF       : device_be[Qspi]),
    .device_wdata_i (reload_busy ? ld_q_wdata : device_wdata[Qspi]),
    .device_rvalid_o(qspi_rvalid),
    .device_rdata_o (qspi_rdata),

    .sck_o  (qspi_sck_o),
    .cs_no  (qspi_cs_no),
    .dq_o   (qspi_dq_o),
    .dq_oe_o(qspi_dq_oe_o),
    .dq_i   (qspi_dq_i)
  );

  assign device_rvalid[Qspi] = qspi_rvalid && !reload_busy;
  assign device_rdata[Qspi]  = qspi_rdata;

  cam_capture #(
    .DefaultTimeout(32'(2 * ClockFrequency))
  ) u_cam (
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

  motion #(
    .Tmr(PeriphTmr)
  ) u_motion (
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
    .endstop_i(motion_endstop_i),
    .tmr_err_o(periph_tmr_err[4])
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
      .host_req_o    (host_req_raw[DbgHost]),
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

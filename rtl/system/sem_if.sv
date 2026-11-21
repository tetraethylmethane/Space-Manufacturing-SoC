// Soft Error Mitigation (SEM) controller interface at soc_pkg::SEM_BASE.
//
// The SEM IP (Vivado, sem v4.1) watches the FPGA's configuration memory
// through ICAP and FRAME_ECC, corrects single-bit upsets, and can inject
// errors on command: the board-side fault campaign. It is built into the
// board top level (rtl/fpga/sem_boolean.sv); in simulation its signals are
// tied off and only the registers here are tested.
//
// Registers, 32-bit accesses:
//   +0x00 STATUS      r  [0] heartbeat, [1] initialization, [2] observation,
//                        [3] correction, [4] classification, [5] injection,
//                        [6] essential, [7] uncorrectable (the SEM status pins)
//   +0x04 CORRECTIONS r  corrections reported (rising edges of correction)
//   +0x08 UNCORR      r  uncorrectable errors reported
//   +0x0C HEARTBEATS  r  heartbeat pulses (the controller is alive while
//                        this keeps counting in observation)
//   +0x10 INJ_LO      rw inject_address[31:0]
//   +0x14 INJ_HI      rw inject_address[39:32] in bits 7:0
//   +0x18 INJECT      w  write Key: one-clock inject_strobe with INJ_HI:INJ_LO
//                        (a command: enter idle, enter observation, inject at
//                        an address; encodings in PG036)
//                     r  number of commands sent
//   +0x1C MON_TX      w  [7:0] a byte for the controller's monitor input
//                        (ASCII commands); dropped when full
//                     r  [0] full, [1] empty
//   +0x20 MON_RX      r  pop a byte the controller sent: [7:0] byte,
//                        [8] valid (0 when there was none)
// Other offsets read 0.
module sem_if #(
  parameter logic [31:0] Key       = 32'h5AFE_C0DE,
  parameter int unsigned FifoDepth = 16,
  parameter int unsigned RegAddr   = 12
) (
  input  logic clk_i,
  input  logic rst_ni,

  input  logic        device_req_i,
  input  logic [31:0] device_addr_i,
  input  logic        device_we_i,
  input  logic [3:0]  device_be_i,
  input  logic [31:0] device_wdata_i,
  output logic        device_rvalid_o,
  output logic [31:0] device_rdata_o,

  // SEM controller.
  input  logic [7:0]  status_i,         // {uncorr, essential, injection, classification,
                                        //  correction, observation, initialization, heartbeat}
  output logic        inject_strobe_o,
  output logic [39:0] inject_address_o,
  input  logic [7:0]  monitor_txdata_i, // controller to firmware
  input  logic        monitor_txwrite_i,
  output logic        monitor_txfull_o,
  output logic [7:0]  monitor_rxdata_o, // firmware to controller
  input  logic        monitor_rxread_i,
  output logic        monitor_rxempty_o,

  output logic        correction_o,     // pulses per correction
  output logic        uncorrectable_o   // pulses per uncorrectable error
);

  localparam logic [RegAddr-1:0] StatusReg = RegAddr'('h00);
  localparam logic [RegAddr-1:0] CorrReg   = RegAddr'('h04);
  localparam logic [RegAddr-1:0] UncorrReg = RegAddr'('h08);
  localparam logic [RegAddr-1:0] HbReg     = RegAddr'('h0C);
  localparam logic [RegAddr-1:0] InjLoReg  = RegAddr'('h10);
  localparam logic [RegAddr-1:0] InjHiReg  = RegAddr'('h14);
  localparam logic [RegAddr-1:0] InjectReg = RegAddr'('h18);
  localparam logic [RegAddr-1:0] MonTxReg  = RegAddr'('h1C);
  localparam logic [RegAddr-1:0] MonRxReg  = RegAddr'('h20);
  localparam int unsigned Pw = $clog2(FifoDepth);

  logic [RegAddr-1:0] reg_a;
  logic wr, rd;
  assign reg_a = device_addr_i[RegAddr-1:0];
  assign wr    = device_req_i &&  device_we_i;
  assign rd    = device_req_i && !device_we_i;

  // Status: synchronise (the controller runs on the same clock, but its
  // outputs are treated as asynchronous for safety) and count edges.
  logic [7:0] st_q, st_prev_q;
  logic [31:0] corr_q, uncorr_q, hb_q, cmds_q, inj_lo_q;
  logic [7:0]  inj_hi_q;
  logic        strobe_q;

  assign correction_o    = st_q[3] && !st_prev_q[3];
  assign uncorrectable_o = st_q[7] && !st_prev_q[7];

  // Two byte FIFOs.
  logic [7:0]  rxf [FifoDepth];   // firmware -> controller
  logic [7:0]  txf [FifoDepth];   // controller -> firmware
  logic [Pw:0] rxf_wr_q, rxf_rd_q, txf_wr_q, txf_rd_q;
  logic        rxf_full, rxf_empty, txf_full, txf_empty, pop;
  assign rxf_full  = (rxf_wr_q - rxf_rd_q) == (Pw+1)'(FifoDepth);
  assign rxf_empty = rxf_wr_q == rxf_rd_q;
  assign txf_full  = (txf_wr_q - txf_rd_q) == (Pw+1)'(FifoDepth);
  assign txf_empty = txf_wr_q == txf_rd_q;
  assign pop       = rd && reg_a == MonRxReg && !txf_empty;

  assign monitor_rxdata_o  = rxf[rxf_rd_q[Pw-1:0]];
  assign monitor_rxempty_o = rxf_empty;
  assign monitor_txfull_o  = txf_full;
  assign inject_strobe_o   = strobe_q;
  assign inject_address_o  = {inj_hi_q, inj_lo_q};

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      st_q      <= '0;
      st_prev_q <= '0;
      corr_q    <= '0;
      uncorr_q  <= '0;
      hb_q      <= '0;
      cmds_q    <= '0;
      inj_lo_q  <= '0;
      inj_hi_q  <= '0;
      strobe_q  <= 1'b0;
      rxf_wr_q  <= '0;
      rxf_rd_q  <= '0;
      txf_wr_q  <= '0;
      txf_rd_q  <= '0;
    end else begin
      st_q      <= status_i;
      st_prev_q <= st_q;
      if (correction_o && corr_q != '1)       corr_q   <= corr_q + 32'd1;
      if (uncorrectable_o && uncorr_q != '1)  uncorr_q <= uncorr_q + 32'd1;
      if (st_q[0] && !st_prev_q[0] && hb_q != '1) hb_q <= hb_q + 32'd1;

      strobe_q <= 1'b0;
      if (wr && reg_a == InjLoReg) inj_lo_q <= device_wdata_i;
      if (wr && reg_a == InjHiReg) inj_hi_q <= device_wdata_i[7:0];
      if (wr && reg_a == InjectReg && device_wdata_i == Key) begin
        strobe_q <= 1'b1;
        if (cmds_q != '1) cmds_q <= cmds_q + 32'd1;
      end

      if (wr && reg_a == MonTxReg && !rxf_full) begin
        rxf[rxf_wr_q[Pw-1:0]] <= device_wdata_i[7:0];
        rxf_wr_q <= rxf_wr_q + 1'b1;
      end
      if (monitor_rxread_i && !rxf_empty) rxf_rd_q <= rxf_rd_q + 1'b1;

      if (monitor_txwrite_i && !txf_full) begin
        txf[txf_wr_q[Pw-1:0]] <= monitor_txdata_i;
        txf_wr_q <= txf_wr_q + 1'b1;
      end
      if (pop) txf_rd_q <= txf_rd_q + 1'b1;
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      device_rvalid_o <= 1'b0;
      device_rdata_o  <= '0;
    end else begin
      device_rvalid_o <= device_req_i;
      device_rdata_o  <= '0;
      if (rd) begin
        case (reg_a)
          StatusReg: device_rdata_o <= {24'b0, st_q};
          CorrReg:   device_rdata_o <= corr_q;
          UncorrReg: device_rdata_o <= uncorr_q;
          HbReg:     device_rdata_o <= hb_q;
          InjLoReg:  device_rdata_o <= inj_lo_q;
          InjHiReg:  device_rdata_o <= {24'b0, inj_hi_q};
          InjectReg: device_rdata_o <= cmds_q;
          MonTxReg:  device_rdata_o <= {30'b0, rxf_empty, rxf_full};
          MonRxReg:  device_rdata_o <= txf_empty ? 32'h0 : {23'b0, 1'b1, txf[txf_rd_q[Pw-1:0]]};
          default:   device_rdata_o <= '0;
        endcase
      end
    end
  end

  logic unused;
  assign unused = ^{device_addr_i[31:RegAddr], device_be_i, device_wdata_i[31:8],
                    st_prev_q[6:4], st_prev_q[2:1]};

endmodule

// System watchdog at soc_pkg::SYSWDT_BASE.
//
// The second stage after the heater watchdog: if firmware stops kicking it,
// it resets the whole SoC (core and peripherals) except itself and the error
// counters, so firmware can read why it restarted. It also resets the SoC at
// once on fault_i (an Ibex major alert) when FaultReset is set, enabled or
// not, because a core that raised a major alert cannot be trusted to act.
//
// Once enabled it cannot be disabled or reconfigured until a power-on reset,
// and it stays enabled through the resets it causes, so the restarted
// firmware must kick it within TIMEOUT.
//
// Registers, 32-bit accesses:
//   +0x00 CTRL     rw  [0] ENABLE: write 1 to enable; 0 is ignored once set
//   +0x04 TIMEOUT  rw  clocks between kicks; reset 100,000,000 (2 s at
//                      50 MHz); writes ignored once enabled; 0 reads back 1
//   +0x08 KICK     w   write Key to restart the count; any other value resets
//                      the SoC at once
//   +0x0C CAUSE    r   cause of the last reset this block made: 0 none,
//                      1 timeout, 2 bad kick, 3 fault
//                  w   write Key to set it back to 0
//   +0x10 COUNT    r   clocks left before the reset
//   +0x14 RESETS   r   [15:0] resets made since power-on, saturating
// While pause_i is high (the image loader holds the core in reset) the count
// stays at TIMEOUT.
// Other offsets read as 0 and ignore writes.
module sys_wdt #(
  parameter logic [31:0] Key            = 32'h5AFE_C0DE,
  parameter logic [31:0] DefaultTimeout = 32'd100_000_000,
  parameter bit          FaultReset     = 1'b1,
  parameter int unsigned ResetClocks    = 16,
  parameter int unsigned AddrWidth      = 32,
  parameter int unsigned DataWidth      = 32,
  parameter int unsigned RegAddr        = 12
) (
  input  logic clk_i,
  input  logic rst_ni,   // power-on reset only

  input  logic                 device_req_i,
  input  logic [AddrWidth-1:0] device_addr_i,
  input  logic                 device_we_i,
  input  logic [3:0]           device_be_i,
  input  logic [DataWidth-1:0] device_wdata_i,
  output logic                 device_rvalid_o,
  output logic [DataWidth-1:0] device_rdata_o,

  input  logic fault_i,
  input  logic pause_i,     // hold the count (the image loader has the core)
  output logic rst_no,      // SoC reset, low for ResetClocks clocks
  output logic reset_o      // pulses when a reset starts
);

  localparam logic [RegAddr-1:0] CtrlReg    = RegAddr'('h00);
  localparam logic [RegAddr-1:0] TimeoutReg = RegAddr'('h04);
  localparam logic [RegAddr-1:0] KickReg    = RegAddr'('h08);
  localparam logic [RegAddr-1:0] CauseReg   = RegAddr'('h0C);
  localparam logic [RegAddr-1:0] CountReg   = RegAddr'('h10);
  localparam logic [RegAddr-1:0] ResetsReg  = RegAddr'('h14);

  localparam logic [1:0] CauseTimeout = 2'd1, CauseBadKick = 2'd2, CauseFault = 2'd3;
  localparam int unsigned HoldW = $clog2(ResetClocks + 1);

  logic [RegAddr-1:0] reg_addr;
  logic               wr, rd;
  assign reg_addr = device_addr_i[RegAddr-1:0];
  // The bus is part of the SoC being reset, so it is ignored while in reset.
  logic               in_reset;
  assign wr       = device_req_i &&  device_we_i && !in_reset;
  assign rd       = device_req_i && !device_we_i;

  logic             enable_q;
  logic [31:0]      timeout_q, count_q;
  logic [1:0]       cause_q;
  logic [15:0]      resets_q;
  logic [HoldW-1:0] hold_q;
  assign in_reset = hold_q != '0;

  logic is_key, kick_ok, kick_bad, timed_out, fault, fire;
  logic [1:0] cause_d;
  assign is_key    = device_wdata_i == Key;
  assign kick_ok   = wr && reg_addr == KickReg && is_key;
  assign kick_bad  = wr && reg_addr == KickReg && !is_key && enable_q;
  assign timed_out = enable_q && count_q == '0;
  assign fault     = FaultReset && fault_i;
  assign fire      = !in_reset && (fault || kick_bad || timed_out);
  assign cause_d   = fault ? CauseFault : kick_bad ? CauseBadKick : CauseTimeout;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      enable_q  <= 1'b0;
      timeout_q <= DefaultTimeout;
      count_q   <= DefaultTimeout;
      cause_q   <= '0;
      resets_q  <= '0;
      hold_q    <= '0;
    end else begin
      if (!enable_q && wr && reg_addr == TimeoutReg) begin
        timeout_q <= (device_wdata_i == '0) ? 32'd1 : device_wdata_i;
      end

      if (fire) begin
        hold_q  <= HoldW'(ResetClocks);
        count_q <= timeout_q;
        cause_q <= cause_d;
        if (resets_q != '1) resets_q <= resets_q + 16'd1;
      end else if (in_reset) begin
        hold_q  <= hold_q - HoldW'(1);
        count_q <= timeout_q;
      end else begin
        if (!enable_q && wr && reg_addr == CtrlReg && device_wdata_i[0]) begin
          enable_q <= 1'b1;
          count_q  <= timeout_q;
        end else if (kick_ok || !enable_q || pause_i) begin
          count_q <= timeout_q;
        end else if (count_q != '0) begin
          count_q <= count_q - 32'd1;
        end
        if (wr && reg_addr == CauseReg && is_key) cause_q <= '0;
      end
    end
  end

  // Registered so the reset is glitch-free.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) rst_no <= 1'b1;
    else         rst_no <= !(fire || (in_reset && hold_q != HoldW'(1)));
  end
  assign reset_o = fire;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      device_rvalid_o <= 1'b0;
      device_rdata_o  <= '0;
    end else begin
      device_rvalid_o <= device_req_i;
      device_rdata_o  <= '0;
      if (rd) begin
        unique case (reg_addr)
          CtrlReg:    device_rdata_o <= {31'b0, enable_q};
          TimeoutReg: device_rdata_o <= timeout_q;
          CauseReg:   device_rdata_o <= {30'b0, cause_q};
          CountReg:   device_rdata_o <= count_q;
          ResetsReg:  device_rdata_o <= {16'b0, resets_q};
          default:    device_rdata_o <= '0;
        endcase
      end
    end
  end

  logic [AddrWidth-1-RegAddr:0] unused_device_addr;
  logic [3:0]                   unused_be;
  assign unused_device_addr = device_addr_i[AddrWidth-1:RegAddr];
  assign unused_be          = device_be_i;

endmodule

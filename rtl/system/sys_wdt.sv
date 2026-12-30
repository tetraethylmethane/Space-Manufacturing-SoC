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
// Firmware can also reset the SoC itself (RESET), for example on an
// unexpected exception. And resync_i starts a deadline: in the triplicated
// core build it rises when one core is outvoted, and that core stays out of
// step until a reset, so the SoC is reset RESYNC clocks later at the latest.
// Firmware should reset sooner, at a safe point, when PENDING is non-zero.
// The deadline runs whether or not the watchdog is enabled. A core that has
// failed for good would bring the mismatch straight back after each reset,
// so after MaxStreak resync resets in a row (none separated by a full RESYNC
// window without a mismatch) the deadline turns itself off until power-on
// and the other two cores carry on, outvoting it. Firmware can also turn it
// off (CTRL bit 1).
//
// Registers, 32-bit accesses:
//   +0x00 CTRL     rw  [0] ENABLE: write 1 to enable; 0 is ignored once set
//                      [1] RESYNC_OFF: write 1 to stop resync resets until
//                      power-on (also set after MaxStreak in a row)
//   +0x04 TIMEOUT  rw  clocks between kicks; reset 100,000,000 (2 s at
//                      50 MHz); writes ignored once enabled; 0 reads back 1
//   +0x08 KICK     w   write Key to restart the count; any other value resets
//                      the SoC at once
//   +0x0C CAUSE    r   cause of the last reset this block made: 0 none,
//                      1 timeout, 2 bad kick, 3 fault, 4 software (RESET),
//                      5 resync deadline
//                  w   write Key to set it back to 0
//   +0x10 COUNT    r   clocks left before the reset
//   +0x14 RESETS   r   [15:0] resets made since power-on, saturating
//   +0x18 RESET    w   write Key to reset the SoC at once; other values are
//                      ignored
//   +0x1C RESYNC   rw  clocks from resync_i to the forced reset; reset
//                      DefaultResync; writes ignored once enabled; 0 reads
//                      back 1
//   +0x20 PENDING  r   clocks left before the resync reset, 0 if none is due
//   +0x24 STREAK   r   resync resets in a row
// While pause_i is high (the image loader holds the core in reset) the count
// stays at TIMEOUT.
// Other offsets read as 0 and ignore writes.
//
// With Tmr set, the state (the reset output included) is held in tmr_reg
// (three copies, voted, rewritten every clock), and tmr_err_o is high while
// the copies disagree.
module sys_wdt #(
  parameter logic [31:0] Key            = 32'h5AFE_C0DE,
  parameter logic [31:0] DefaultTimeout = 32'd100_000_000,
  parameter logic [31:0] DefaultResync  = 32'd5_000_000,
  parameter bit          FaultReset     = 1'b1,
  parameter int unsigned MaxStreak      = 3,
  parameter int unsigned ResetClocks    = 16,
  parameter int unsigned AddrWidth      = 32,
  parameter int unsigned DataWidth      = 32,
  parameter int unsigned RegAddr        = 12,
  parameter bit          Tmr            = 1'b0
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
  input  logic resync_i,    // a core was outvoted: reset within RESYNC clocks
  input  logic pause_i,     // hold the count (the image loader has the core)
  output logic rst_no,      // SoC reset, low for ResetClocks clocks
  output logic reset_o,     // pulses when a reset starts
  output logic tmr_err_o
);

  localparam logic [RegAddr-1:0] CtrlReg    = RegAddr'('h00);
  localparam logic [RegAddr-1:0] TimeoutReg = RegAddr'('h04);
  localparam logic [RegAddr-1:0] KickReg    = RegAddr'('h08);
  localparam logic [RegAddr-1:0] CauseReg   = RegAddr'('h0C);
  localparam logic [RegAddr-1:0] CountReg   = RegAddr'('h10);
  localparam logic [RegAddr-1:0] ResetsReg  = RegAddr'('h14);
  localparam logic [RegAddr-1:0] ResetReg   = RegAddr'('h18);
  localparam logic [RegAddr-1:0] ResyncReg  = RegAddr'('h1C);
  localparam logic [RegAddr-1:0] PendingReg = RegAddr'('h20);
  localparam logic [RegAddr-1:0] StreakReg  = RegAddr'('h24);

  localparam logic [2:0] CauseTimeout = 3'd1, CauseBadKick = 3'd2, CauseFault = 3'd3,
                         CauseSoftware = 3'd4, CauseResync = 3'd5;
  localparam int unsigned HoldW = $clog2(ResetClocks + 1);

  logic [RegAddr-1:0] reg_addr;
  logic               wr, rd;
  assign reg_addr = device_addr_i[RegAddr-1:0];
  // The bus is part of the SoC being reset, so it is ignored while in reset.
  logic               in_reset;
  assign wr       = device_req_i &&  device_we_i && !in_reset;
  assign rd       = device_req_i && !device_we_i;

  logic             enable_q;
  logic [31:0]      timeout_q, count_q, resync_q, pend_q, quiet_q;
  logic             pending_q, resync_off_q;
  logic [7:0]       streak_q;
  logic [2:0]       cause_q;
  logic [15:0]      resets_q;
  logic [HoldW-1:0] hold_q;
  assign in_reset = hold_q != '0;

  logic is_key, kick_ok, kick_bad, timed_out, fault, sw_reset, resync_due, fire;
  logic [2:0] cause_d;
  assign is_key    = device_wdata_i == Key;
  assign kick_ok   = wr && reg_addr == KickReg && is_key;
  assign kick_bad  = wr && reg_addr == KickReg && !is_key && enable_q;
  assign timed_out = enable_q && count_q == '0;
  assign fault     = FaultReset && fault_i;
  assign sw_reset  = wr && reg_addr == ResetReg && is_key;
  assign resync_due = pending_q && pend_q == '0;
  assign fire      = !in_reset && (fault || kick_bad || sw_reset || resync_due || timed_out);
  assign cause_d   = fault      ? CauseFault    :
                     kick_bad   ? CauseBadKick  :
                     sw_reset   ? CauseSoftware :
                     resync_due ? CauseResync   : CauseTimeout;

  typedef struct packed {
    logic             enable;
    logic [31:0]      timeout, count, resync, pend, quiet;
    logic             pending, resync_off;
    logic [7:0]       streak;
    logic [2:0]       cause;
    logic [15:0]      resets;
    logic [HoldW-1:0] hold;
    logic             rst_n;
  } state_t;
  // Reset value from a constant function: an assignment pattern with a
  // parameter in it trips Verilator's WIDTHCONCAT when the parent passes an
  // unsized value.
  function automatic state_t state_reset();
    state_t r = '0;
    r.timeout = DefaultTimeout;
    r.count   = DefaultTimeout;
    r.resync  = DefaultResync;
    r.rst_n   = 1'b1;
    return r;
  endfunction
  localparam state_t StateReset = state_reset();
  state_t s_q, s_d;

  assign enable_q     = s_q.enable;
  assign timeout_q    = s_q.timeout;
  assign count_q      = s_q.count;
  assign resync_q     = s_q.resync;
  assign pend_q       = s_q.pend;
  assign quiet_q      = s_q.quiet;
  assign pending_q    = s_q.pending;
  assign resync_off_q = s_q.resync_off;
  assign streak_q     = s_q.streak;
  assign cause_q      = s_q.cause;
  assign resets_q     = s_q.resets;
  assign hold_q       = s_q.hold;
  // Registered so the reset is glitch-free.
  assign rst_no       = s_q.rst_n;

  always_comb begin
    s_d = s_q;
    if (!enable_q && wr && reg_addr == TimeoutReg) begin
      s_d.timeout = (device_wdata_i == '0) ? 32'd1 : device_wdata_i;
    end
    if (!enable_q && wr && reg_addr == ResyncReg) begin
      s_d.resync = (device_wdata_i == '0) ? 32'd1 : device_wdata_i;
    end

    // The resync deadline: started by resync_i, ended by any reset. A
    // full RESYNC window without a mismatch ends a streak.
    if (fire || in_reset) begin
      s_d.pending = 1'b0;
      s_d.pend    = '0;
      s_d.quiet   = '0;
    end else if (pending_q) begin
      if (pend_q != '0) s_d.pend = pend_q - 32'd1;
    end else if (resync_i && !resync_off_q) begin
      s_d.pending = 1'b1;
      s_d.pend    = resync_q;
    end else if (resync_i) begin
      s_d.quiet   = '0;
    end else if (streak_q != '0) begin
      if (quiet_q >= resync_q) s_d.streak = '0;
      else                     s_d.quiet  = quiet_q + 32'd1;
    end
    if (fire && cause_d == CauseResync) begin
      if (streak_q != '1) s_d.streak = streak_q + 8'd1;
      if (32'(streak_q) + 1 >= MaxStreak) s_d.resync_off = 1'b1;
    end
    if (wr && reg_addr == CtrlReg && device_wdata_i[1]) s_d.resync_off = 1'b1;
    if (resync_off_q) begin
      s_d.pending = 1'b0;
      s_d.pend    = '0;
    end

    if (fire) begin
      s_d.hold   = HoldW'(ResetClocks);
      s_d.count  = timeout_q;
      s_d.cause  = cause_d;
      if (resets_q != '1) s_d.resets = resets_q + 16'd1;
    end else if (in_reset) begin
      s_d.hold   = hold_q - HoldW'(1);
      s_d.count  = timeout_q;
    end else begin
      if (!enable_q && wr && reg_addr == CtrlReg && device_wdata_i[0]) begin
        s_d.enable = 1'b1;
        s_d.count  = timeout_q;
      end else if (kick_ok || !enable_q || pause_i) begin
        s_d.count = timeout_q;
      end else if (count_q != '0) begin
        s_d.count = count_q - 32'd1;
      end
      if (wr && reg_addr == CauseReg && is_key) s_d.cause = '0;
    end

    s_d.rst_n = !(fire || (in_reset && hold_q != HoldW'(1)));
  end

  tmr_reg #(
    .Width     ($bits(state_t)),
    .ResetValue(StateReset),
    .Enable    (Tmr)
  ) u_state (
    .clk_i (clk_i),
    .rst_ni(rst_ni),
    .d_i   (s_d),
    .q_o   (s_q),
    .err_o (tmr_err_o)
  );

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
          CtrlReg:    device_rdata_o <= {30'b0, resync_off_q, enable_q};
          TimeoutReg: device_rdata_o <= timeout_q;
          CauseReg:   device_rdata_o <= {29'b0, cause_q};
          CountReg:   device_rdata_o <= count_q;
          ResetsReg:  device_rdata_o <= {16'b0, resets_q};
          ResyncReg:  device_rdata_o <= resync_q;
          PendingReg: device_rdata_o <= pending_q ? pend_q : '0;
          StreakReg:  device_rdata_o <= {24'b0, streak_q};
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

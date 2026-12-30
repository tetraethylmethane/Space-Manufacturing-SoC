// Heater watchdog at soc_pkg::WDOG_BASE.
//
// Heaters may only be on while firmware is alive. heater_en_o is high only
// while the watchdog is enabled and has not expired, so:
//   - before firmware enables it (any program that never uses it, a demo, a
//     crash during boot), every heater output is held off;
//   - once enabled it cannot be disabled or reconfigured until reset;
//   - if firmware stops kicking for TIMEOUT clocks, or writes anything but the
//     key to KICK (a runaway write), it expires and the heaters go off. They
//     stay off until firmware writes the key to STATUS.
//
// Registers, 32-bit accesses:
//   +0x00 CTRL      rw  [0] ENABLE: write 1 to enable; 0 is ignored once set
//   +0x04 TIMEOUT   rw  clocks between kicks; reset 50,000,000 (1 s at
//                       50 MHz); writes ignored once enabled; 0 reads back 1
//   +0x08 KICK      w   write Key to restart the count; any other value
//                       expires the watchdog at once (BAD_KICK)
//   +0x0C STATUS    r   [0] EXPIRED, [1] ARMED (= heater_en_o), [2] BAD_KICK
//                   w   write Key to clear EXPIRED and BAD_KICK and restart
//                       the count; other values are ignored
//   +0x10 COUNT     r   clocks left before expiry
//   +0x14 EXPIRIES  r   [15:0] expiries since reset, saturating
// Other offsets read as 0 and ignore writes.
//
// With Tmr set, the state is held in tmr_reg (three copies, voted, rewritten
// every clock), and tmr_err_o is high while the copies disagree.
module watchdog #(
  parameter logic [31:0] Key            = 32'h5AFE_C0DE,
  parameter logic [31:0] DefaultTimeout = 32'd50_000_000,
  parameter int unsigned AddrWidth      = 32,
  parameter int unsigned DataWidth      = 32,
  parameter int unsigned RegAddr        = 12,
  parameter bit          Tmr            = 1'b0
) (
  input  logic clk_i,
  input  logic rst_ni,

  input  logic                 device_req_i,
  input  logic [AddrWidth-1:0] device_addr_i,
  input  logic                 device_we_i,
  input  logic [3:0]           device_be_i,
  input  logic [DataWidth-1:0] device_wdata_i,
  output logic                 device_rvalid_o,
  output logic [DataWidth-1:0] device_rdata_o,

  output logic heater_en_o,
  output logic expired_o,
  output logic tmr_err_o
);

  localparam logic [RegAddr-1:0] CtrlReg     = RegAddr'('h00);
  localparam logic [RegAddr-1:0] TimeoutReg  = RegAddr'('h04);
  localparam logic [RegAddr-1:0] KickReg     = RegAddr'('h08);
  localparam logic [RegAddr-1:0] StatusReg   = RegAddr'('h0C);
  localparam logic [RegAddr-1:0] CountReg    = RegAddr'('h10);
  localparam logic [RegAddr-1:0] ExpiriesReg = RegAddr'('h14);

  logic [RegAddr-1:0] reg_addr;
  logic               wr, rd;
  assign reg_addr = device_addr_i[RegAddr-1:0];
  assign wr       = device_req_i &&  device_we_i;
  assign rd       = device_req_i && !device_we_i;

  logic        enable_q, expired_q, bad_kick_q;
  logic [31:0] timeout_q, count_q;
  logic [15:0] expiries_q;

  logic is_key, kick_ok, kick_bad, clear, timed_out, expire;
  assign is_key    = (device_wdata_i == Key);
  assign kick_ok   = wr && reg_addr == KickReg && is_key;
  assign kick_bad  = wr && reg_addr == KickReg && !is_key;
  assign clear     = wr && reg_addr == StatusReg && is_key;
  assign timed_out = enable_q && count_q == '0;
  // Expire once: further faults while expired do not count again.
  assign expire    = !expired_q && (timed_out || (enable_q && kick_bad));

  // The state, as one vector so it can be voted as one register.
  typedef struct packed {
    logic        enable, expired, bad_kick;
    logic [31:0] timeout, count;
    logic [15:0] expiries;
  } state_t;
  // Reset value from a constant function: an assignment pattern with a
  // parameter in it trips Verilator's WIDTHCONCAT when the parent passes an
  // unsized value.
  function automatic state_t state_reset();
    state_t r = '0;
    r.timeout = DefaultTimeout;
    r.count   = DefaultTimeout;
    return r;
  endfunction
  localparam state_t StateReset = state_reset();
  state_t s_q, s_d;

  assign enable_q   = s_q.enable;
  assign expired_q  = s_q.expired;
  assign bad_kick_q = s_q.bad_kick;
  assign timeout_q  = s_q.timeout;
  assign count_q    = s_q.count;
  assign expiries_q = s_q.expiries;

  always_comb begin
    s_d = s_q;
    if (!enable_q && wr && reg_addr == TimeoutReg) begin
      s_d.timeout = (device_wdata_i == '0) ? 32'd1 : device_wdata_i;
    end

    if (!enable_q && wr && reg_addr == CtrlReg && device_wdata_i[0]) begin
      s_d.enable = 1'b1;
      s_d.count  = timeout_q;
    end else if (enable_q) begin
      if (clear || (kick_ok && !expired_q)) begin
        s_d.count = timeout_q;
      end else if (count_q != '0) begin
        s_d.count = count_q - 32'd1;
      end
      if (expire || (kick_bad && expired_q)) s_d.count = '0;
    end

    if (clear) begin
      s_d.expired  = 1'b0;
      s_d.bad_kick = 1'b0;
    end else if (expire) begin
      s_d.expired = 1'b1;
      if (kick_bad) s_d.bad_kick = 1'b1;
      if (expiries_q != '1) s_d.expiries = expiries_q + 16'd1;
    end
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

  assign heater_en_o = enable_q && !expired_q;
  assign expired_o   = expired_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      device_rvalid_o <= 1'b0;
      device_rdata_o  <= '0;
    end else begin
      device_rvalid_o <= device_req_i;
      device_rdata_o  <= '0;
      if (rd) begin
        unique case (reg_addr)
          CtrlReg:     device_rdata_o <= {31'b0, enable_q};
          TimeoutReg:  device_rdata_o <= timeout_q;
          StatusReg:   device_rdata_o <= {29'b0, bad_kick_q, heater_en_o, expired_q};
          CountReg:    device_rdata_o <= count_q;
          ExpiriesReg: device_rdata_o <= {16'b0, expiries_q};
          default:     device_rdata_o <= '0;
        endcase
      end
    end
  end

  logic [AddrWidth-1-RegAddr:0] unused_device_addr;
  logic [3:0]                   unused_be;
  assign unused_device_addr = device_addr_i[AddrWidth-1:RegAddr];
  assign unused_be          = device_be_i;

endmodule

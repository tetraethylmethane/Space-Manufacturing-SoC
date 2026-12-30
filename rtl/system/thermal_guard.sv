// Thermal interlock at soc_pkg::TGUARD_BASE.
//
// Turns heaters off in hardware when a temperature reading leaves its window,
// whatever the firmware is doing. It listens to the XADC samples that
// xadc_host reads (sample_*_i), so it needs no bus traffic of its own.
//
// Each of the Channels channels watches one XADC register (ChanAddr) and
// guards a set of PWM channels (ChanMask). A channel trips when FILTER
// samples in a row fall outside [LO, HI], or when no sample has arrived for
// STALE clocks; its heaters then stay off until firmware clears the trip with
// the key, which only works once the reading is back inside the window.
// The window catches an open or shorted sensor as well as over-temperature.
//
// Like the heater watchdog, guarded heaters are off until firmware arms the
// block, and arming locks the configuration until reset.
//
// Registers, 32-bit accesses:
//   +0x00 CTRL     rw  [0] ARM: write 1 to arm; 0 is ignored once set
//   +0x04 STATUS   r   [0] ARMED, [1] TRIPPED (any channel),
//                      [Channels+7:8] TRIP per channel,
//                      [Channels+15:16] STALE per channel (cause of trip)
//                  w   write Key to clear the trips of channels whose last
//                      reading is fresh and inside the window
//   +0x08 TRIPS    r   [15:0] trips since reset, saturating
//   +0x0C ALLOW    r   PWM channels currently allowed by this block
//   +0x10 FILTER   rw  samples in a row needed to trip, 1-15; reset 3
//   +0x14 STALE    rw  clocks without a sample before a trip; reset 5,000,000
//                      (100 ms at 50 MHz); 0 reads back 1
//   +0x20 + 8n LO_n rw lowest good 12-bit code of channel n
//   +0x24 + 8n HI_n rw highest good 12-bit code of channel n
//   +0x60 + 4n LAST_n r last 12-bit code of channel n
// FILTER, STALE, LO and HI ignore writes once armed. Other offsets read 0.
//
// With Tmr set, the state is held in tmr_reg (three copies, voted, rewritten
// every clock), and tmr_err_o is high while the copies disagree.
module thermal_guard #(
  parameter int unsigned Channels  = 3,
  parameter int unsigned PwmWidth  = 16,
  parameter logic [31:0] Key       = 32'h5AFE_C0DE,
  // XADC DRP address, PWM channels guarded and reset window of each channel.
  parameter logic [Channels-1:0][6:0]          ChanAddr = '0,
  parameter logic [Channels-1:0][PwmWidth-1:0] ChanMask = '0,
  parameter logic [Channels-1:0][11:0]         ChanLo   = '0,
  parameter logic [Channels-1:0][11:0]         ChanHi   = '1,
  parameter logic [31:0] DefaultStale  = 32'd5_000_000,
  parameter logic [3:0]  DefaultFilter = 4'd3,
  parameter int unsigned AddrWidth = 32,
  parameter int unsigned DataWidth = 32,
  parameter int unsigned RegAddr   = 12,
  parameter bit          Tmr       = 1'b0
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

  // One XADC result: register address and raw value (code in [15:4]).
  input  logic        sample_valid_i,
  input  logic [6:0]  sample_addr_i,
  input  logic [15:0] sample_data_i,

  // PWM channels allowed to be on. Channels in no ChanMask are always allowed.
  output logic [PwmWidth-1:0] allow_o,
  output logic                trip_o,    // pulses when a channel trips
  output logic                tmr_err_o
);

  localparam logic [RegAddr-1:0] CtrlReg   = RegAddr'('h00);
  localparam logic [RegAddr-1:0] StatusReg = RegAddr'('h04);
  localparam logic [RegAddr-1:0] TripsReg  = RegAddr'('h08);
  localparam logic [RegAddr-1:0] AllowReg  = RegAddr'('h0C);
  localparam logic [RegAddr-1:0] FilterReg = RegAddr'('h10);
  localparam logic [RegAddr-1:0] StaleReg  = RegAddr'('h14);
  localparam logic [RegAddr-1:0] WinBase   = RegAddr'('h20);
  localparam logic [RegAddr-1:0] LastBase  = RegAddr'('h60);

  logic [RegAddr-1:0] reg_addr;
  logic               wr, rd, cfg_wr;
  assign reg_addr = device_addr_i[RegAddr-1:0];
  assign wr       = device_req_i &&  device_we_i;
  assign rd       = device_req_i && !device_we_i;

  logic        arm_q;
  logic [3:0]  filter_q;
  logic [31:0] stale_q;
  logic [15:0] trips_q;
  assign cfg_wr = wr && !arm_q;

  logic [11:0] lo_q   [Channels];
  logic [11:0] hi_q   [Channels];
  logic [11:0] last_q [Channels];
  logic [3:0]  bad_q  [Channels];   // out-of-window samples in a row
  logic [31:0] age_q  [Channels];   // clocks since the last sample
  logic [Channels-1:0] trip_q, stale_trip_q, fresh_q, new_trip, chan_err;

  logic clear;
  assign clear = wr && reg_addr == StatusReg && device_wdata_i == Key;

  // One channel's state. The reset value comes from a constant function (at
  // module scope: one may not be declared under generate), as for GlobReset
  // below.
  typedef struct packed {
    logic [11:0] lo, hi, last;
    logic [3:0]  bad;
    logic [31:0] age;
    logic        fresh, trip, stale_trip;
  } chan_t;
  function automatic chan_t chan_reset(int unsigned k);
    chan_t r = '0;
    r.lo = ChanLo[k];
    r.hi = ChanHi[k];
    return r;
  endfunction

  for (genvar n = 0; n < Channels; n++) begin : g_chan
    logic        hit, out_win, ok_now, trip_now, stale_now;
    logic [11:0] code;
    assign hit      = sample_valid_i && sample_addr_i == ChanAddr[n];
    assign code     = sample_data_i[15:4];
    assign out_win  = code < lo_q[n] || code > hi_q[n];
    assign ok_now   = fresh_q[n] && !(last_q[n] < lo_q[n] || last_q[n] > hi_q[n]);
    assign trip_now = arm_q && hit && out_win && (32'(bad_q[n]) + 32'd1 >= 32'(filter_q));
    assign stale_now = arm_q && !hit && age_q[n] >= stale_q;
    assign new_trip[n] = !trip_q[n] && (trip_now || stale_now);

    localparam chan_t ChanReset = chan_reset(n);
    chan_t c_q, c_d;

    assign lo_q[n]         = c_q.lo;
    assign hi_q[n]         = c_q.hi;
    assign last_q[n]       = c_q.last;
    assign bad_q[n]        = c_q.bad;
    assign age_q[n]        = c_q.age;
    assign fresh_q[n]      = c_q.fresh;
    assign trip_q[n]       = c_q.trip;
    assign stale_trip_q[n] = c_q.stale_trip;

    always_comb begin
      c_d = c_q;
      if (cfg_wr && reg_addr == WinBase + RegAddr'(8 * n)) c_d.lo = device_wdata_i[11:0];
      if (cfg_wr && reg_addr == WinBase + RegAddr'(8 * n + 4)) c_d.hi = device_wdata_i[11:0];

      if (hit) begin
        c_d.last  = code;
        c_d.age   = '0;
        c_d.fresh = 1'b1;
        c_d.bad   = !out_win ? 4'd0 : (bad_q[n] == 4'hF ? 4'hF : bad_q[n] + 4'd1);
      end else if (age_q[n] != '1) begin
        c_d.age = age_q[n] + 32'd1;
        if (age_q[n] >= stale_q) c_d.fresh = 1'b0;
      end

      if (new_trip[n]) begin
        c_d.trip       = 1'b1;
        c_d.stale_trip = stale_now;
      end else if (clear && ok_now) begin
        c_d.trip       = 1'b0;
        c_d.stale_trip = 1'b0;
      end
    end

    tmr_reg #(
      .Width     ($bits(chan_t)),
      .ResetValue(ChanReset),
      .Enable    (Tmr)
    ) u_chan (
      .clk_i (clk_i),
      .rst_ni(rst_ni),
      .d_i   (c_d),
      .q_o   (c_q),
      .err_o (chan_err[n])
    );
  end

  typedef struct packed {
    logic        arm;
    logic [3:0]  filter;
    logic [31:0] stale;
    logic [15:0] trips;
  } glob_t;
  // Reset value from a constant function: an assignment pattern with a
  // parameter in it trips Verilator's WIDTHCONCAT when the parent passes an
  // unsized value.
  function automatic glob_t glob_reset();
    glob_t r = '0;
    r.filter = DefaultFilter;
    r.stale  = DefaultStale;
    return r;
  endfunction
  localparam glob_t GlobReset = glob_reset();
  glob_t g_q, g_d;
  logic  glob_err;

  assign arm_q    = g_q.arm;
  assign filter_q = g_q.filter;
  assign stale_q  = g_q.stale;
  assign trips_q  = g_q.trips;

  always_comb begin
    g_d = g_q;
    if (!arm_q && wr && reg_addr == CtrlReg && device_wdata_i[0]) g_d.arm = 1'b1;
    if (cfg_wr && reg_addr == FilterReg) begin
      g_d.filter = (device_wdata_i[3:0] == '0) ? 4'd1 : device_wdata_i[3:0];
    end
    if (cfg_wr && reg_addr == StaleReg) begin
      g_d.stale = (device_wdata_i == '0) ? 32'd1 : device_wdata_i;
    end
    if (|new_trip && trips_q != '1) g_d.trips = trips_q + 16'd1;
  end

  tmr_reg #(
    .Width     ($bits(glob_t)),
    .ResetValue(GlobReset),
    .Enable    (Tmr)
  ) u_glob (
    .clk_i (clk_i),
    .rst_ni(rst_ni),
    .d_i   (g_d),
    .q_o   (g_q),
    .err_o (glob_err)
  );

  assign tmr_err_o = glob_err || |chan_err;

  // A guarded channel is on only while armed and none of its guards tripped.
  logic [PwmWidth-1:0] blocked;
  always_comb begin
    blocked = '0;
    for (int n = 0; n < Channels; n++) begin
      if (!arm_q || trip_q[n]) blocked |= ChanMask[n];
    end
  end
  assign allow_o = ~blocked;
  assign trip_o  = |new_trip;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      device_rvalid_o <= 1'b0;
      device_rdata_o  <= '0;
    end else begin
      device_rvalid_o <= device_req_i;
      device_rdata_o  <= '0;
      if (rd) begin
        case (reg_addr)
          CtrlReg:   device_rdata_o <= {31'b0, arm_q};
          StatusReg: device_rdata_o <= (32'(stale_trip_q) << 16) | (32'(trip_q) << 8) |
                                       {30'b0, |trip_q, arm_q};
          TripsReg:  device_rdata_o <= {16'b0, trips_q};
          AllowReg:  device_rdata_o <= 32'(allow_o);
          FilterReg: device_rdata_o <= {28'b0, filter_q};
          StaleReg:  device_rdata_o <= stale_q;
          default: begin
            for (int n = 0; n < Channels; n++) begin
              if (reg_addr == WinBase + RegAddr'(8 * n))     device_rdata_o <= {20'b0, lo_q[n]};
              if (reg_addr == WinBase + RegAddr'(8 * n + 4)) device_rdata_o <= {20'b0, hi_q[n]};
              if (reg_addr == LastBase + RegAddr'(4 * n))    device_rdata_o <= {20'b0, last_q[n]};
            end
          end
        endcase
      end
    end
  end

  logic [AddrWidth-1-RegAddr:0] unused_device_addr;
  logic [3:0]                   unused_be;
  logic [3:0]                   unused_sample;
  assign unused_device_addr = device_addr_i[AddrWidth-1:RegAddr];
  assign unused_be          = device_be_i;
  assign unused_sample      = sample_data_i[3:0];

endmodule

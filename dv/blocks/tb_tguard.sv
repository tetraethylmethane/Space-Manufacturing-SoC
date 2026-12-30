// Block test for the thermal interlock at TGUARD_BASE. Three channels as in
// the SoC (bed, chamber, die), with a 300-clock STALE reset value so stale
// trips are quick. Samples are driven straight onto the sample port.
module tb_tguard #(parameter bit Tmr = 1'b0);
  logic        clk = 1'b0, rst_n = 1'b0;
  logic        req = 1'b0, we = 1'b0;
  logic [3:0]  be = '0;
  logic [31:0] addr = '0, wdata = '0;
  logic        rvalid, err;
  logic [31:0] rdata;

  assign err = 1'b0;

  always #10 clk = ~clk;

  `include "bus_tasks.svh"

  localparam int unsigned N = 3;
  localparam logic [31:0] Base = soc_pkg::TGUARD_BASE;
  localparam logic [31:0] Key  = 32'h5AFE_C0DE;
  localparam logic [31:0] DefStale = 32'd300;
  localparam logic [31:0] Ctrl = Base + 'h00, Status = Base + 'h04, Trips = Base + 'h08,
                          Allow = Base + 'h0C, Filter = Base + 'h10, Stale = Base + 'h14;
  localparam logic [N-1:0][6:0]  CAddr = {7'h00, 7'h18, 7'h10};
  localparam logic [N-1:0][15:0] CMask = {16'h7000, 16'h4000, 16'h2000};
  localparam logic [N-1:0][11:0] CLo   = {12'd0, 12'd100, 12'd200};
  localparam logic [N-1:0][11:0] CHi   = {12'd2911, 12'd3900, 12'd3800};

  logic        s_valid = 1'b0;
  logic [6:0]  s_addr = '0;
  logic [15:0] s_data = '0;
  logic [15:0] allow;
  logic        trip;

  thermal_guard #(
    .Channels(N), .PwmWidth(16), .ChanAddr(CAddr), .ChanMask(CMask),
    .ChanLo(CLo), .ChanHi(CHi), .DefaultStale(DefStale), .Tmr(Tmr)
  ) dut (
    .clk_i          (clk),
    .rst_ni         (rst_n),
    .device_req_i   (req),
    .device_addr_i  (addr),
    .device_we_i    (we),
    .device_be_i    (be),
    .device_wdata_i (wdata),
    .device_rvalid_o(rvalid),
    .device_rdata_o (rdata),
    .sample_valid_i (s_valid),
    .sample_addr_i  (s_addr),
    .sample_data_i  (s_data),
    .allow_o        (allow),
    .trip_o         (trip),
    .tmr_err_o      ()
  );
  `include "tmr_upset.svh"
  if (Tmr) begin : g_upsets
    `TMR_UPSETS(dut.tmr_err_o, 23, 4, 0: `TMR_FLIP(dut.u_glob) 1: `TMR_FLIP(dut.g_chan[0].u_chan) 2: `TMR_FLIP(dut.g_chan[1].u_chan) 3: `TMR_FLIP(dut.g_chan[2].u_chan))
  end


  // Reference model, written from the register description.
  bit          m_arm;
  int unsigned m_filter, m_stale, m_trips;
  int unsigned m_lo [N], m_hi [N], m_last [N], m_bad [N], m_age [N];
  bit          m_trip [N], m_stl [N], m_fresh [N];
  int          trip_pulses = 0, model_trips = 0;
  logic [31:0] snap;

  function automatic bit in_win(int n, int unsigned c);
    return c >= m_lo[n] && c <= m_hi[n];
  endfunction

  function automatic logic [15:0] m_allow();
    logic [15:0] b = '0;
    for (int n = 0; n < N; n++) if (!m_arm || m_trip[n]) b |= CMask[n];
    return ~b;
  endfunction

  task automatic model_reset();
    m_arm = 0; m_filter = 3; m_stale = DefStale; m_trips = 0;
    for (int n = 0; n < N; n++) begin
      m_lo[n] = CLo[n]; m_hi[n] = CHi[n]; m_last[n] = 0; m_bad[n] = 0; m_age[n] = 0;
      m_trip[n] = 0; m_stl[n] = 0; m_fresh[n] = 0;
    end
  endtask

  always @(posedge clk) begin
    if (!rst_n) begin
      model_reset();
    end else begin
      // Check outputs against the model state before this edge.
      check(allow == m_allow(), $sformatf("ALLOW %h, model %h", allow, m_allow()));
      for (int n = 0; n < N; n++) begin
        check(dut.trip_q[n] == m_trip[n], $sformatf("trip[%0d] %b, model %b", n, dut.trip_q[n], m_trip[n]));
      end
      if (trip) trip_pulses++;
      if (req && !we && addr == Status) snap = status_exp();
      begin
        bit any_new = 0;
        bit clr = req && we && addr == Status && wdata == Key;
        for (int n = 0; n < N; n++) begin
          bit hit = s_valid && s_addr == CAddr[n];
          int unsigned c = s_data[15:4];
          bit new_t = 0;
          if (m_arm && !m_trip[n]) begin
            if (hit && !in_win(n, c) && m_bad[n] + 1 >= m_filter) begin
              new_t = 1; m_stl[n] = 0;
            end else if (!hit && m_age[n] >= m_stale) begin
              new_t = 1; m_stl[n] = 1;
            end
          end
          if (!new_t && clr && m_fresh[n] && in_win(n, m_last[n])) begin
            m_trip[n] = 0; m_stl[n] = 0;
          end
          if (req && we && !m_arm && addr == Base + 'h20 + 8 * n) m_lo[n] = wdata[11:0];
          if (req && we && !m_arm && addr == Base + 'h24 + 8 * n) m_hi[n] = wdata[11:0];
          if (hit) begin
            m_bad[n] = in_win(n, c) ? 0 : (m_bad[n] == 15 ? 15 : m_bad[n] + 1);
            m_last[n] = c; m_age[n] = 0; m_fresh[n] = 1;
          end else begin
            if (m_age[n] >= m_stale) m_fresh[n] = 0;
            m_age[n]++;
          end
          if (new_t) begin m_trip[n] = 1; any_new = 1; end
        end
        if (any_new) begin
          model_trips++;
          if (m_trips != 16'hFFFF) m_trips++;
        end
        if (req && we && !m_arm) begin
          if (addr == Filter) m_filter = wdata[3:0] == 0 ? 1 : wdata[3:0];
          if (addr == Stale)  m_stale  = wdata == 0 ? 1 : wdata;
        end
        if (req && we && addr == Ctrl && wdata[0]) m_arm = 1;
      end
    end
  end

  task automatic expect_reg(input logic [31:0] a, input logic [31:0] exp, input string what);
    logic [31:0] r;
    bus_read(a, r);
    check(r == exp, $sformatf("%s: read %h, expected %h", what, r, exp));
  endtask

  task automatic idle(input int n);
    repeat (n) @(negedge clk);
  endtask

  // One sample of channel n with a 12-bit code, then a gap.
  task automatic sample(input int n, input int unsigned code, input int gap = 2);
    @(negedge clk);
    s_valid = 1'b1; s_addr = CAddr[n]; s_data = 16'(code << 4) | 16'h0005;
    @(negedge clk);
    s_valid = 1'b0;
    idle(gap);
  endtask

  task automatic good_all();
    sample(0, 1000, 0); sample(1, 1000, 0); sample(2, 2600, 0);
  endtask

  function automatic logic [31:0] status_exp();
    logic [31:0] s = {31'b0, m_arm};
    for (int n = 0; n < N; n++) begin
      if (m_trip[n]) s |= 32'h2 | (32'h100 << n);
      if (m_stl[n])  s |= 32'h1_0000 << n;
    end
    return s;
  endfunction

  logic [31:0] r;
  int          p0;

  initial begin
    idle(3);
    rst_n = 1'b1;
    idle(2);

    // Reset: disarmed, guarded heaters off, everything else allowed.
    expect_reg(Ctrl, 0, "CTRL after reset");
    expect_reg(Status, 0, "STATUS after reset");
    expect_reg(Allow, 32'h0000_8FFF, "ALLOW after reset");
    expect_reg(Filter, 3, "FILTER after reset");
    expect_reg(Stale, DefStale, "STALE after reset");
    for (int n = 0; n < N; n++) begin
      expect_reg(Base + 'h20 + 8 * n, CLo[n], $sformatf("LO%0d after reset", n));
      expect_reg(Base + 'h24 + 8 * n, CHi[n], $sformatf("HI%0d after reset", n));
    end
    expect_reg(Base + 'h18, 0, "unused offset");
    expect_reg(Base + 'h80, 0, "offset past the channels");

    // Disarmed: readings are recorded but never trip, and the heaters stay off.
    for (int i = 0; i < 6; i++) sample(0, 4000);
    expect_reg(Base + 'h60, 4000, "LAST0 records while disarmed");
    expect_reg(Status, 0, "no trip while disarmed");
    idle(400);
    expect_reg(Status, 0, "no stale trip while disarmed");
    bus_write(Status, Key);
    expect_reg(Allow, 32'h0000_8FFF, "clear does not arm");

    // Configuration before arming; 0 reads back 1.
    bus_write(Filter, 0);  expect_reg(Filter, 1, "FILTER 0 reads 1");
    bus_write(Stale, 0);   expect_reg(Stale, 1, "STALE 0 reads 1");
    bus_write(Filter, 32'hFFFF_FFF4); expect_reg(Filter, 4, "FILTER keeps bits 3:0");
    bus_write(Stale, DefStale);
    bus_write(Base + 'h20, 300); bus_write(Base + 'h24, 3500);
    expect_reg(Base + 'h20, 300, "LO0 written");
    expect_reg(Base + 'h24, 3500, "HI0 written");
    bus_write(Base + 'h20, 32'hFFFF_F000 | 200);
    expect_reg(Base + 'h20, 200, "LO0 keeps 12 bits");
    bus_write(Base + 'h24, 3800);

    // Arm with fresh, good readings: all heaters allowed.
    good_all();
    bus_write(Ctrl, 1);
    expect_reg(Ctrl, 1, "armed");
    expect_reg(Allow, 32'h0000_FFFF, "all allowed once armed");

    // Locked once armed.
    bus_write(Ctrl, 0);           expect_reg(Ctrl, 1, "CTRL 0 ignored once armed");
    bus_write(Filter, 9);         expect_reg(Filter, 4, "FILTER locked");
    bus_write(Stale, 99_999);     expect_reg(Stale, DefStale, "STALE locked");
    bus_write(Base + 'h24, 4095); expect_reg(Base + 'h24, 3800, "HI0 locked");
    bus_write(Base + 'h30, 0);    expect_reg(Base + 'h30, 0, "LO2 locked");

    // FILTER: three high readings and a good one do not trip; four do.
    p0 = trip_pulses;
    for (int i = 0; i < 3; i++) sample(0, 3801);
    sample(0, 3800);
    expect_reg(Status, 1, "3 bad samples then a good one: no trip");
    sample(1, 1000); sample(2, 2600);
    for (int i = 0; i < 4; i++) sample(0, 4095);
    expect_reg(Status, status_exp(), "4 bad samples trip channel 0");
    check(m_trip[0] && !m_stl[0], "model: channel 0 over-range trip");
    expect_reg(Allow, 32'h0000_DFFF, "only the bed heater blocked");
    expect_reg(Trips, 1, "TRIPS 1");
    check(trip_pulses == p0 + 1, "one trip pulse");
    // Bad samples from other channels' addresses or other XADC registers do nothing.
    for (int i = 0; i < 5; i++) begin
      @(negedge clk); s_valid = 1; s_addr = 7'h11; s_data = 16'hFFF0;
      @(negedge clk); s_valid = 0;
    end
    expect_reg(Status, status_exp(), "other addresses ignored");

    // A clear while the reading is still out of range does nothing; after a
    // good reading a wrong key does nothing and the key clears.
    bus_write(Status, Key);
    expect_reg(Status, status_exp(), "clear refused while out of range");
    check(m_trip[0], "model agrees: still tripped");
    sample(0, 1000);
    bus_write(Status, Key ^ 1);
    expect_reg(Status, status_exp(), "wrong key ignored");
    good_all();
    bus_write(Status, Key);
    expect_reg(Status, 1, "trip cleared");
    expect_reg(Allow, 32'h0000_FFFF, "bed heater allowed again");

    // Low side: an open or shorted thermistor reads below LO.
    for (int i = 0; i < 4; i++) sample(1, 50);
    expect_reg(Status, status_exp(), "chamber channel trips low");
    expect_reg(Allow, 32'h0000_BFFF, "only the chamber heater blocked");
    good_all();
    bus_write(Status, Key);

    // Stale: channel 1 stops sending while the others carry on.
    p0 = trip_pulses;
    for (int i = 0; i < 40; i++) begin sample(0, 1000, 3); sample(2, 2600, 3); end
    expect_reg(Status, status_exp(), "channel 1 stale trip");
    check(m_trip[1] && m_stl[1], "model: stale trip on channel 1");
    check(trip_pulses == p0 + 1, "one pulse for the stale trip");
    bus_write(Status, Key);
    expect_reg(Status, status_exp(), "stale trip not cleared without a fresh reading");
    good_all();
    bus_write(Status, Key);
    expect_reg(Status, 1, "stale trip cleared after a fresh reading");

    // The die channel guards all three heaters.
    for (int i = 0; i < 4; i++) sample(2, 3000);
    expect_reg(Allow, 32'h0000_8FFF, "die over-temperature blocks every heater");
    good_all();
    bus_write(Status, Key);
    expect_reg(Allow, 32'h0000_FFFF, "die trip cleared");

    // Random: samples, gaps, clears and wrong keys, checked every clock by
    // the model above.
    for (int i = 0; i < 20000; i++) begin
      int k = $urandom_range(0, 99);
      if (k < 70) begin
        int n = $urandom_range(0, N - 1);
        int unsigned c = $urandom_range(0, 99) < 85 ? $urandom_range(m_lo[n], m_hi[n])
                                                    : $urandom_range(0, 4095);
        sample(n, c, $urandom_range(0, 4));
      end else if (k < 80) begin
        bus_write(Status, $urandom_range(0, 3) == 0 ? $urandom() : Key);
      end else if (k < 85) begin
        idle($urandom_range(50, 350));
      end else begin
        bus_read(Status, r);
        check(r == snap, $sformatf("random: STATUS %h, model %h", r, snap));
      end
    end
    expect_reg(Trips, m_trips, "TRIPS matches the model");
    check(trip_pulses == model_trips, "trip pulses match the model");
    check(model_trips > 50, $sformatf("random run tripped only %0d times", model_trips));

    // Reset disarms and blocks the heaters again.
    rst_n = 1'b0; idle(2); rst_n = 1'b1; idle(2);
    expect_reg(Allow, 32'h0000_8FFF, "ALLOW after a second reset");
    expect_reg(Trips, 0, "TRIPS after reset");

    if (Tmr) begin
      check(tmr_flips > 0, "no upsets were injected");
      $display("  %0d upsets injected into the tmr copies, all outvoted", tmr_flips);
    end
    finish("tb_tguard");
  end
endmodule

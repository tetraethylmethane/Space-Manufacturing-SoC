// Block test for the step/direction motion generator at MOTION_BASE.
// A wire monitor records every STEP rising edge per axis and checks the pin
// timing the stepper drivers need; the tests check step counts and spacing
// to the clock.
module tb_motion #(parameter bit Tmr = 1'b0);
  logic        clk = 1'b0, rst_n = 1'b0;
  logic        req = 1'b0, we = 1'b0;
  logic [3:0]  be = '0;
  logic [31:0] addr = '0, wdata = '0;
  logic        rvalid, err;
  logic [31:0] rdata;

  assign err = 1'b0;  // the motion block has no err output

  always #10 clk = ~clk;

  `include "bus_tasks.svh"

  localparam int NumAxes = 4, Depth = 16, Pulse = 125, MinInt = 250;
  localparam logic [31:0] Base = soc_pkg::MOTION_BASE;
  localparam logic [31:0] CTRL = Base + 32'h100, ACTIVE = Base + 32'h104, ENABLE = Base + 32'h108;
  localparam logic [31:0] MODE = Base + 32'h10C;

  logic [NumAxes-1:0] step, dir, en, endstop = '0;

  motion #(.Tmr(Tmr)) dut (
    .clk_i          (clk),
    .rst_ni         (rst_n),
    .device_req_i   (req),
    .device_addr_i  (addr),
    .device_we_i    (we),
    .device_be_i    (be),
    .device_wdata_i (wdata),
    .device_rvalid_o(rvalid),
    .device_rdata_o (rdata),
    .step_o         (step),
    .dir_o          (dir),
    .en_o           (en),
    .endstop_i      (endstop),
    .tmr_err_o      ()
  );
  `include "tmr_upset.svh"
  if (Tmr) begin : g_upsets
    `TMR_UPSETS(dut.tmr_err_o, 23, 6, 0: `TMR_FLIP(dut.u_glob) 1: `TMR_FLIP(dut.u_xy) 2: `TMR_FLIP(dut.g_axis[0].u_state) 3: `TMR_FLIP(dut.g_axis[1].u_state) 4: `TMR_FLIP(dut.g_axis[2].u_state) 5: `TMR_FLIP(dut.g_axis[3].u_state))
  end


  // ------------------------------------------------------- wire monitor ---
  int cyc = 0;
  int rises [NumAxes][$];  // clock of each STEP rising edge
  bit rdir  [NumAxes][$];  // DIR pin at that edge
  int last_rise [NumAxes] = '{default: -1};
  int last_dir_change [NumAxes] = '{default: -100000};
  int width_errs = 0, hold_errs = 0, setup_errs = 0, min_setup = 1 << 30;
  logic [NumAxes-1:0] step_q = '0, dir_q = '0;

  always @(posedge clk) begin
    #1;
    cyc++;
    for (int a = 0; a < NumAxes; a++) begin
      if (dir[a] != dir_q[a]) begin
        if (step[a] || step_q[a]) hold_errs++;  // DIR moved while STEP high
        last_dir_change[a] = cyc;
      end
      if (step[a] && !step_q[a]) begin
        rises[a].push_back(cyc);
        rdir[a].push_back(dir[a]);
        if (cyc - last_dir_change[a] < min_setup) min_setup = cyc - last_dir_change[a];
        if (cyc - last_dir_change[a] < MinInt - Pulse - 2) setup_errs++;
        last_rise[a] = cyc;
      end
      if (!step[a] && step_q[a] && cyc - last_rise[a] != Pulse) width_errs++;
    end
    step_q = step;
    dir_q  = dir;
  end

  // ------------------------------------------------------------ helpers ---
  function automatic logic [31:0] areg(int a, int off);
    return Base + 32'(a * 32'h20 + off);
  endfunction

  task automatic push(int a, int interval, int add, int count, bit d);
    bus_write(areg(a, 'h00), 32'(interval));
    bus_write(areg(a, 'h04), 32'(add) & 32'hFFFF);
    bus_write(areg(a, 'h08), {d, 15'b0, 16'(count)});
  endtask

  task automatic wait_idle(int a);
    logic [31:0] r;
    do bus_read(areg(a, 'h0C), r); while (r[0] || !r[2]);
  endtask

  task automatic clear_log();
    for (int a = 0; a < NumAxes; a++) begin
      rises[a].delete();
      rdir[a].delete();
    end
  endtask

  // Spacing between consecutive steps of axis a, from index i0 on.
  task automatic expect_spacing(int a, int i0, int want[$], string what);
    for (int i = 0; i < want.size(); i++) begin
      if (i0 + i + 1 >= rises[a].size()) begin
        check(0, $sformatf("%s: only %0d steps", what, rises[a].size()));
        return;
      end
      check(rises[a][i0+i+1] - rises[a][i0+i] == want[i],
            $sformatf("%s: gap %0d is %0d clocks, want %0d", what, i,
                      rises[a][i0+i+1] - rises[a][i0+i], want[i]));
    end
  endtask

  logic [31:0] r;
  int          t0, n, xy_home, want[$];

  initial begin
    repeat (3) @(negedge clk);
    rst_n = 1'b1;

    // Reset: queues empty, nothing active, pins low.
    bus_read(areg(0, 'h0C), r);
    check(r == 32'h4, $sformatf("axis 0 STATUS %h after reset, want 4 (empty)", r));
    bus_read(ACTIVE, r);
    check(r == 0, "ACTIVE not 0 after reset");
    check(step == 0 && dir == 0 && en == 0, "pins not low after reset");

    // ENABLE drives the enable pins; POSITION and CONFIG read back.
    bus_write(ENABLE, 32'hF);
    check(en == 4'hF, "ENABLE did not reach the pins");
    bus_write(areg(1, 'h10), 32'hFFFF_FFF6);
    bus_read(areg(1, 'h10), r);
    check(r == 32'hFFFF_FFF6, "POSITION write/read");
    bus_write(areg(1, 'h10), 0);
    bus_write(areg(3, 'h14), 32'hA);
    bus_read(areg(3, 'h14), r);
    check(r == 32'hA, "CONFIG write/read");
    bus_write(areg(3, 'h14), 0);

    // Constant speed: 10 steps, 1000 clocks apart, first 1000 after RUN.
    push(0, 1000, 0, 10, 1);
    t0 = cyc;
    bus_write(CTRL, 1);
    wait_idle(0);
    check(rises[0].size() == 10, $sformatf("constant: %0d steps, want 10", rises[0].size()));
    check(rises[0][0] - t0 >= 1000 && rises[0][0] - t0 <= 1004,
          $sformatf("constant: first step %0d clocks after RUN", rises[0][0] - t0));
    want = '{1000, 1000, 1000, 1000, 1000, 1000, 1000, 1000, 1000};
    expect_spacing(0, 0, want, "constant");
    bus_read(areg(0, 'h10), r);
    check(r == 10, $sformatf("position %0d after 10 forward steps", $signed(r)));
    foreach (rdir[0][i]) check(rdir[0][i] == 1'b1, "constant: DIR low on a forward step");

    // Acceleration: the interval falls by 100 after every step.
    clear_log();
    push(0, 2000, -100, 8, 1);
    wait_idle(0);
    want = '{1900, 1800, 1700, 1600, 1500, 1400, 1300};
    expect_spacing(0, 0, want, "accelerate");

    // The interval never goes below MinInterval, at the start or after ADD.
    clear_log();
    push(0, 400, -100, 5, 1);
    wait_idle(0);
    want = '{300, 250, 250, 250};
    expect_spacing(0, 0, want, "clamp");
    clear_log();
    t0 = cyc;
    push(0, 10, 0, 2, 1);
    wait_idle(0);
    want = '{250};
    expect_spacing(0, 0, want, "minimum start");

    // Segments join with no gap, including a change of direction.
    bus_write(CTRL, 0);
    clear_log();
    bus_write(areg(0, 'h10), 0);
    push(0, 1000, 0, 3, 1);
    push(0, 600, 0, 3, 0);
    bus_write(CTRL, 1);
    wait_idle(0);
    want = '{1000, 1000, 600, 600, 600};
    expect_spacing(0, 0, want, "join");
    check(rdir[0].size() == 6 && rdir[0][2] == 1 && rdir[0][3] == 0, "join: DIR did not change between segments");
    bus_read(areg(0, 'h10), r);
    check(r == 0, $sformatf("position %0d after 3 forward and 3 back", $signed(r)));

    // Coordination: loaded with RUN clear, two axes step on the same clock.
    // Axis 0 dwells 500 then steps every 1000; axis 1 steps every 1500.
    bus_write(CTRL, 0);
    clear_log();
    push(0, 500, 0, 0, 1);
    push(0, 1000, 0, 4, 1);
    push(1, 1500, 0, 4, 1);
    bus_write(CTRL, 1);
    wait_idle(0);
    wait_idle(1);
    check(rises[0].size() == 4 && rises[1].size() == 4, "coordinated: wrong step counts");
    check(rises[0][0] == rises[1][0], $sformatf("coordinated: first steps %0d and %0d", rises[0][0], rises[1][0]));
    check(rises[0][3] - rises[0][0] == 3000 && rises[1][3] - rises[1][0] == 4500, "coordinated: rates wrong");

    // Queue flags: 16 fit, the 17th is dropped and flagged; abort empties.
    bus_write(CTRL, 0);
    for (int i = 0; i < Depth; i++) push(2, 1000, 0, 1, 1);
    bus_read(areg(2, 'h0C), r);
    check(r[1] && !r[2] && r[12:8] == 16, $sformatf("full queue STATUS %h", r));
    push(2, 1000, 0, 1, 1);
    bus_read(areg(2, 'h0C), r);
    check(r[4] && r[12:8] == 16, $sformatf("overflow not flagged, STATUS %h", r));
    bus_write(areg(2, 'h0C), 32'h10);
    bus_read(areg(2, 'h0C), r);
    check(!r[4], "overflow flag not cleared");
    bus_write(CTRL, 2);
    bus_read(areg(2, 'h0C), r);
    check(r[2] && r[12:8] == 0, $sformatf("abort did not empty the queue, STATUS %h", r));

    // Abort stops a running axis at once; the position is kept.
    clear_log();
    bus_write(areg(2, 'h10), 0);
    push(2, 300, 0, 1000, 1);
    bus_write(CTRL, 1);
    repeat (300 * 5 + 20) @(negedge clk);
    bus_write(CTRL, 3);  // abort, RUN stays set
    n = rises[2].size();
    repeat (2000) @(negedge clk);
    check(rises[2].size() == n, "steps after abort");
    bus_read(areg(2, 'h10), r);
    check(r == n, $sformatf("position %0d after abort, %0d steps seen", r, n));
    bus_read(areg(2, 'h0C), r);
    check(!r[0] && r[2], "axis still active after abort");

    // Endstop: active high, stops moves with DIR = 0. Moving away is allowed.
    clear_log();
    bus_write(areg(2, 'h14), 32'h6);
    push(2, 300, 0, 1000, 0);
    repeat (300 * 10 + 50) @(negedge clk);
    endstop[2] = 1'b1;
    n = rises[2].size();
    repeat (2000) @(negedge clk);
    check(rises[2].size() <= n + 1, $sformatf("%0d steps after the endstop", rises[2].size() - n));
    bus_read(areg(2, 'h0C), r);
    check(r[3] && !r[0] && r[2], $sformatf("endstop stop not flagged or queue kept, STATUS %h", r));
    bus_read(areg(2, 'h18), r);
    check(r == 1, "ENDSTOP input not readable");
    clear_log();
    push(2, 300, 0, 5, 1);  // away from the endstop
    wait_idle(2);
    check(rises[2].size() == 5, $sformatf("move away from endstop: %0d steps, want 5", rises[2].size()));
    clear_log();
    push(2, 300, 0, 5, 0);  // towards it again: stopped before any step
    repeat (2000) @(negedge clk);
    check(rises[2].size() == 0, "stepped into an active endstop");
    endstop[2] = 1'b0;
    bus_write(areg(2, 'h0C), 32'h8);
    bus_read(areg(2, 'h0C), r);
    check(!r[3], "endstop flag not cleared");

    // CONFIG bit 0 inverts the DIR pin only.
    clear_log();
    bus_write(areg(3, 'h14), 32'h1);
    push(3, 300, 0, 3, 1);
    wait_idle(3);
    check(rises[3].size() == 3 && rdir[3][0] == 0, "DIR not inverted");
    bus_read(areg(3, 'h10), r);
    check(r == 3, "inverted DIR changed the position count");

    // CoreXY mode: X = A + B and Y = A - B, endstops 0 and 1 are X and Y.
    bus_write(areg(3, 'h14), 0);
    bus_write(MODE, 1);
    bus_read(MODE, r);
    check(r == 1, "MODE write/read");
    bus_write(areg(0, 'h14), 32'h6);  // stop on endstop, active high, at the minimum
    bus_write(areg(1, 'h14), 32'h6);
    bus_write(areg(0, 'h10), 0);
    bus_write(areg(1, 'h10), 0);
    bus_write(CTRL, 0);

    // Homing X: A- and B- together; the X endstop stops both motors.
    clear_log();
    push(0, 300, 0, 1000, 0);
    push(1, 300, 0, 1000, 0);
    bus_write(CTRL, 1);  // loaded with RUN clear, so A and B step together
    repeat (300 * 10 + 50) @(negedge clk);
    endstop[0] = 1'b1;
    repeat (3000) @(negedge clk);
    n = rises[0].size();
    check(rises[1].size() == n, $sformatf("X homing: A made %0d steps, B %0d", n, rises[1].size()));
    check(n >= 10 && n <= 10 + 2 + 2, $sformatf("X homing: %0d steps, want 10 plus at most XyTol + 1", n));
    for (int a = 0; a < 2; a++) begin
      bus_read(areg(a, 'h0C), r);
      check(r[3] && !r[0] && r[2], $sformatf("X homing: axis %0d STATUS %h, want stopped, flagged, empty", a, r));
      bus_write(areg(a, 'h0C), 32'h8);
    end
    bus_read(areg(0, 'h10), r);
    xy_home = $signed(r);
    bus_read(areg(1, 'h10), r);
    xy_home += $signed(r);

    // Along the wall (+Y: A+ and B-) with X triggered: allowed. RUN is set, so
    // B starts a few clocks after A and X dips by a step between them.
    clear_log();
    push(0, 300, 0, 20, 1);
    push(1, 300, 0, 20, 0);
    wait_idle(0);
    wait_idle(1);
    check(rises[0].size() == 20 && rises[1].size() == 20,
          $sformatf("+Y along the X wall: %0d and %0d steps, want 20", rises[0].size(), rises[1].size()));

    // Away from X (A+, B+): allowed.
    clear_log();
    push(0, 300, 0, 10, 1);
    push(1, 300, 0, 10, 1);
    wait_idle(0);
    wait_idle(1);
    check(rises[0].size() == 10 && rises[1].size() == 10, "away from the X endstop: not 10 steps each");

    // Back towards X: stopped where homing stopped, give or take a step.
    clear_log();
    push(0, 300, 0, 100, 0);
    push(1, 300, 0, 100, 0);
    repeat (300 * 40) @(negedge clk);
    bus_read(areg(0, 'h10), r);
    n = $signed(r);
    bus_read(areg(1, 'h10), r);
    n += $signed(r);
    check(n >= xy_home - 2 && n <= xy_home + 2,
          $sformatf("towards X again: stopped at X = %0d steps, homing stopped at %0d", n, xy_home));
    bus_read(areg(0, 'h0C), r);
    check(!r[0] && r[2], "towards X again: A still running");
    bus_read(areg(1, 'h0C), r);
    check(!r[0] && r[2], "towards X again: B still running");

    // A diagonal on B alone (B-: X- and Y+) with X triggered: stopped too.
    for (int a = 0; a < 2; a++) bus_write(areg(a, 'h0C), 32'h8);
    clear_log();
    push(1, 300, 0, 50, 0);
    repeat (300 * 60) @(negedge clk);
    check(rises[1].size() <= 2 + 1, $sformatf("B- into the X endstop: %0d steps", rises[1].size()));

    // Homing Y: A- and B+; the Y endstop stops both.
    bus_write(CTRL, 0);
    endstop[0] = 1'b0;
    for (int a = 0; a < 2; a++) bus_write(areg(a, 'h0C), 32'h8);
    clear_log();
    push(0, 300, 0, 1000, 0);
    push(1, 300, 0, 1000, 1);
    bus_write(CTRL, 1);
    repeat (300 * 10 + 50) @(negedge clk);
    endstop[1] = 1'b1;
    repeat (3000) @(negedge clk);
    check(rises[0].size() == rises[1].size() && rises[0].size() <= 10 + 2 + 2,
          $sformatf("Y homing: %0d and %0d steps", rises[0].size(), rises[1].size()));
    bus_read(areg(1, 'h0C), r);
    check(r[3] && !r[0], $sformatf("Y homing: axis 1 STATUS %h", r));
    endstop[1] = 1'b0;

    // Homing Y with the trigger at Y = 0: the coordinate then goes negative
    // from a non-negative trigger point, which an unsigned compare misses
    // (found by the printer firmware re-homing after a skipped step).
    bus_write(CTRL, 0);
    for (int a = 0; a < 2; a++) bus_write(areg(a, 'h0C), 32'h8);
    bus_write(areg(0, 'h10), 5);           // A = 5
    bus_write(areg(1, 'h10), 32'hFFFF_FFFB);  // B = -5: Y = 10
    clear_log();
    push(0, 300, 0, 1000, 0);
    push(1, 300, 0, 1000, 1);
    bus_write(CTRL, 1);
    repeat (300 * 5 + 150) @(negedge clk);  // five steps each: Y = 0
    endstop[1] = 1'b1;
    repeat (3000) @(negedge clk);
    check(rises[0].size() == rises[1].size() && rises[0].size() <= 5 + 2,
          $sformatf("Y homing across 0: %0d and %0d steps", rises[0].size(), rises[1].size()));
    bus_read(areg(1, 'h0C), r);
    check(r[3] && !r[0], $sformatf("Y homing across 0: axis 1 STATUS %h", r));
    bus_write(CTRL, 0);
    endstop[1] = 1'b0;
    for (int a = 0; a < 2; a++) begin
      bus_write(areg(a, 'h0C), 32'h8);
      bus_write(areg(a, 'h14), 0);
    end
    bus_write(MODE, 0);

    // Unused offsets read 0.
    bus_read(Base + 32'h80, r);
    check(r == 0, "axis 4 reads non-zero");
    bus_read(Base + 32'h200, r);
    check(r == 0, "offset 0x200 reads non-zero");

    // Pin timing over every step of the test.
    check(width_errs == 0, $sformatf("%0d STEP pulses not %0d clocks wide", width_errs, Pulse));
    check(hold_errs == 0, $sformatf("%0d DIR changes while STEP high", hold_errs));
    check(setup_errs == 0, $sformatf("%0d steps too soon after a DIR change (min %0d)", setup_errs, min_setup));

    if (Tmr) begin
      check(tmr_flips > 0, "no upsets were injected");
      $display("  %0d upsets injected into the tmr copies, all outvoted", tmr_flips);
    end
    finish("tb_motion");
  end

  initial begin
    #20ms;
    $display("FAIL tb_motion: timeout");
    $finish;
  end
endmodule

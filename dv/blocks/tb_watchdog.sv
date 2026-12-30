// Block test for the heater watchdog at WDOG_BASE. Built with a 200-clock
// timeout reset value so expiries are quick; the 1 s reset value of the SoC
// build is only a parameter.
module tb_watchdog #(parameter bit Tmr = 1'b0);
  logic        clk = 1'b0, rst_n = 1'b0;
  logic        req = 1'b0, we = 1'b0;
  logic [3:0]  be = '0;
  logic [31:0] addr = '0, wdata = '0;
  logic        rvalid, err;
  logic [31:0] rdata;
  logic        heater_en, expired;

  assign err = 1'b0;  // the watchdog has no err output

  always #10 clk = ~clk;

  `include "bus_tasks.svh"

  localparam logic [31:0] Base    = soc_pkg::WDOG_BASE;
  localparam logic [31:0] Key     = 32'h5AFE_C0DE;
  localparam logic [31:0] Default = 32'd200;
  localparam logic [31:0] Ctrl = Base + 'h00, Timeout = Base + 'h04, Kick = Base + 'h08,
                          Status = Base + 'h0C, Count = Base + 'h10, Expiries = Base + 'h14;

  watchdog #(.DefaultTimeout(Default), .Tmr(Tmr)) dut (
    .clk_i          (clk),
    .rst_ni         (rst_n),
    .device_req_i   (req),
    .device_addr_i  (addr),
    .device_we_i    (we),
    .device_be_i    (be),
    .device_wdata_i (wdata),
    .device_rvalid_o(rvalid),
    .device_rdata_o (rdata),
    .heater_en_o    (heater_en),
    .expired_o      (expired),
    .tmr_err_o      ()
  );
  `include "tmr_upset.svh"
  if (Tmr) begin : g_upsets
    `TMR_UPSETS(dut.tmr_err_o, 23, 1, 0: `TMR_FLIP(dut.u_state))
  end


  // Clock of the last good kick or clear, and of each heater turn-off.
  int cyc = 0, restart_cyc = 0, off_cyc = 0, offs = 0;
  logic heater_en_q = 1'b0;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (req && we && wdata == Key && (addr == Kick || addr == Status)) restart_cyc <= cyc;
    heater_en_q <= heater_en;
    if (heater_en_q && !heater_en) begin
      off_cyc <= cyc - 1;  // seen one clock late through heater_en_q
      offs    <= offs + 1;
    end
    // The heater enable is exactly "enabled and not expired".
    if (rst_n) check(heater_en == (dut.enable_q && !expired), "heater_en_o != ENABLE && !EXPIRED");
  end

  task automatic expect_reg(input logic [31:0] a, input logic [31:0] exp, input string what);
    logic [31:0] r;
    bus_read(a, r);
    check(r == exp, $sformatf("%s: read %h, expected %h", what, r, exp));
  endtask

  task automatic idle(input int n);
    repeat (n) @(negedge clk);
  endtask

  logic [31:0] r;
  int          t;

  initial begin
    idle(3);
    rst_n = 1'b1;
    idle(2);

    // Reset: disabled, heaters held off.
    expect_reg(Ctrl, 0, "CTRL after reset");
    expect_reg(Timeout, Default, "TIMEOUT after reset");
    expect_reg(Status, 0, "STATUS after reset");
    expect_reg(Expiries, 0, "EXPIRIES after reset");
    expect_reg(Base + 'h18, 0, "unused offset");
    check(!heater_en, "heaters enabled after reset");

    // Before enabling, no write turns the heaters on and a bad kick is not a fault.
    bus_write(Kick, 32'h1234_5678);
    bus_write(Status, Key);
    bus_write(Ctrl, 0);
    idle(300);
    expect_reg(Status, 0, "STATUS while disabled");
    check(!heater_en, "heaters on while disabled");

    // TIMEOUT: 0 reads back 1, then the test value.
    bus_write(Timeout, 0);
    expect_reg(Timeout, 1, "TIMEOUT written 0");
    bus_write(Timeout, 120);
    expect_reg(Timeout, 120, "TIMEOUT written 120");

    // Enable: armed, and locked.
    bus_write(Ctrl, 1);
    expect_reg(Status, 32'h2, "STATUS after enable");
    check(heater_en, "heaters not allowed after enable");
    bus_write(Ctrl, 0);
    bus_write(Timeout, 5000);
    expect_reg(Ctrl, 1, "CTRL after writing 0 while enabled");
    expect_reg(Timeout, 120, "TIMEOUT after writing while enabled");

    // Kicking within the timeout keeps it armed.
    for (int i = 0; i < 30; i++) begin
      bus_write(Kick, Key);
      idle(100);
    end
    check(offs == 0, "expired while being kicked");
    expect_reg(Status, 32'h2, "STATUS while kicked");

    // Stop kicking: off exactly TIMEOUT + 1 clocks after the last kick.
    bus_write(Kick, Key);
    idle(200);
    check(offs == 1, "did not expire once kicks stopped");
    t = off_cyc - restart_cyc;
    check(t == 121, $sformatf("expired %0d clocks after the kick, expected 121", t));
    expect_reg(Status, 32'h1, "STATUS after timeout");
    expect_reg(Count, 0, "COUNT after timeout");
    expect_reg(Expiries, 1, "EXPIRIES after one timeout");

    // A kick does not re-arm an expired watchdog; neither does a wrong clear.
    bus_write(Kick, Key);
    bus_write(Status, 32'h1);
    bus_write(Status, 32'hFFFF_FFFF);
    idle(10);
    expect_reg(Status, 32'h1, "STATUS after kick and wrong clears while expired");
    check(!heater_en, "heaters re-enabled without the clear key");

    // The key clears it and restarts the count.
    bus_write(Status, Key);
    expect_reg(Status, 32'h2, "STATUS after clear");
    bus_read(Count, r);
    check(r > 100 && r <= 120, $sformatf("COUNT after clear is %0d", r));
    idle(200);
    t = off_cyc - restart_cyc;
    check(offs == 2 && t == 121, $sformatf("expiry after clear: %0d offs, %0d clocks", offs, t));
    bus_write(Status, Key);

    // A wrong kick expires it at once.
    bus_write(Kick, 32'h5AFE_C0DF);
    check(!heater_en, "heaters still on the clock after a bad kick");
    expect_reg(Status, 32'h5, "STATUS after a bad kick");
    expect_reg(Expiries, 3, "EXPIRIES after a bad kick");
    bus_write(Kick, 0);
    expect_reg(Expiries, 3, "a second fault while expired counted again");
    bus_write(Status, Key);
    expect_reg(Status, 32'h2, "STATUS after clearing a bad kick");

    // EXPIRIES saturates.
    for (int i = 3; i < 65540; i++) begin
      bus_write(Kick, 0);
      bus_write(Status, Key);
    end
    expect_reg(Expiries, 32'hFFFF, "EXPIRIES saturates");

    if (Tmr) begin
      check(tmr_flips > 0, "no upsets were injected");
      $display("  %0d upsets injected into the tmr copies, all outvoted", tmr_flips);
    end
    finish("tb_watchdog");
  end

  initial begin
    #50ms;
    $display("FAIL tb_watchdog: timeout");
    $finish;
  end
endmodule

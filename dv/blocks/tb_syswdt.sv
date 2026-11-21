// Block test for the system watchdog at SYSWDT_BASE. Built with a 200-clock
// timeout reset value so resets are quick. A second instance with FaultReset
// off shares the inputs and is only checked for ignoring fault_i.
module tb_syswdt;
  logic        clk = 1'b0, rst_n = 1'b0;
  logic        req = 1'b0, we = 1'b0;
  logic [3:0]  be = '0;
  logic [31:0] addr = '0, wdata = '0;
  logic        rvalid, err;
  logic [31:0] rdata;
  logic        fault = 1'b0, pause = 1'b0, soc_rst_n, reset_p, soc_rst2_n;

  assign err = 1'b0;

  always #10 clk = ~clk;

  `include "bus_tasks.svh"

  localparam logic [31:0] Base    = soc_pkg::SYSWDT_BASE;
  localparam logic [31:0] Key     = 32'h5AFE_C0DE;
  localparam logic [31:0] Default = 32'd200;
  localparam logic [31:0] Ctrl = Base + 'h00, Timeout = Base + 'h04, Kick = Base + 'h08,
                          Cause = Base + 'h0C, Count = Base + 'h10, Resets = Base + 'h14;

  sys_wdt #(.DefaultTimeout(Default)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .device_req_i(req), .device_addr_i(addr), .device_we_i(we), .device_be_i(be),
    .device_wdata_i(wdata), .device_rvalid_o(rvalid), .device_rdata_o(rdata),
    .fault_i(fault), .pause_i(pause), .rst_no(soc_rst_n), .reset_o(reset_p)
  );

  sys_wdt #(.DefaultTimeout(Default), .FaultReset(1'b0)) dut2 (
    .clk_i(clk), .rst_ni(rst_n),
    .device_req_i(req), .device_addr_i(addr), .device_we_i(we), .device_be_i(be),
    .device_wdata_i(wdata), .device_rvalid_o(), .device_rdata_o(),
    .fault_i(fault), .pause_i(pause), .rst_no(soc_rst2_n), .reset_o()
  );

  // Clock counter, the clock of each reset start, and the length of each
  // SoC reset.
  int cyc = 0, fire_cyc = -1, fires = 0, low_len = 0, last_low = 0, lows = 0;
  int last_kick = 0;
  always @(posedge clk) begin
    cyc <= cyc + 1;
    if (reset_p) begin fire_cyc <= cyc; fires <= fires + 1; end
    if (rst_n && !soc_rst_n) low_len <= low_len + 1;
    else if (low_len != 0) begin last_low <= low_len; lows <= lows + 1; low_len <= 0; end
    if (rst_n) check(dut2.cause_q != 2'd3, "FaultReset=0 instance reset for a fault");
    if (rst_n && req && we && addr == Kick && wdata == Key && soc_rst_n) last_kick <= cyc;
  end

  task automatic expect_reg(input logic [31:0] a, input logic [31:0] exp, input string what);
    logic [31:0] r;
    bus_read(a, r);
    check(r == exp, $sformatf("%s: read %h, expected %h", what, r, exp));
  endtask

  task automatic idle(input int n);
    repeat (n) @(negedge clk);
  endtask

  task automatic wait_reset_done();
    while (soc_rst_n == 1'b1) @(negedge clk);
    while (soc_rst_n == 1'b0) @(negedge clk);
    idle(1);
  endtask

  task automatic pulse_fault();
    @(negedge clk); fault = 1'b1; @(negedge clk); fault = 1'b0;
  endtask

  logic [31:0] r;
  int          f0, k;

  initial begin
    idle(3);
    rst_n = 1'b1;
    idle(2);

    expect_reg(Ctrl, 0, "CTRL after reset");
    expect_reg(Timeout, Default, "TIMEOUT after reset");
    expect_reg(Cause, 0, "CAUSE after reset");
    expect_reg(Resets, 0, "RESETS after reset");
    expect_reg(Base + 'h18, 0, "unused offset");
    check(soc_rst_n, "SoC held in reset at power-on");

    // Disabled: no timeout and a bad kick is ignored.
    idle(600);
    bus_write(Kick, 32'h1234);
    idle(5);
    check(fires == 0, "reset while disabled");
    expect_reg(Count, Default, "COUNT held while disabled");

    // TIMEOUT is writable until enabled; 0 reads back 1.
    bus_write(Timeout, 0);   expect_reg(Timeout, 1, "TIMEOUT 0 reads 1");
    bus_write(Timeout, 150); expect_reg(Timeout, 150, "TIMEOUT written");

    // A fault resets the SoC even when disabled, for exactly 16 clocks.
    f0 = cyc;
    pulse_fault();
    bus_write(Timeout, 777);  // during the reset: ignored
    wait_reset_done();
    check(fires == 1, "one reset for a fault");
    check(fire_cyc == f0 + 1, $sformatf("fault reset at %0d, expected %0d", fire_cyc, f0 + 1));
    check(last_low == 16, $sformatf("SoC reset low for %0d clocks", last_low));
    expect_reg(Cause, 3, "CAUSE fault");
    expect_reg(Resets, 1, "RESETS 1");
    expect_reg(Ctrl, 0, "a fault does not enable it");
    // CAUSE: a wrong key is ignored, the key clears it.
    bus_write(Cause, Key ^ 32'h8000_0000); expect_reg(Cause, 3, "wrong key leaves CAUSE");
    bus_write(Cause, Key);                 expect_reg(Cause, 0, "key clears CAUSE");

    // Enable; locked from then on.
    bus_write(Ctrl, 1);
    expect_reg(Ctrl, 1, "enabled");
    bus_write(Ctrl, 0);       expect_reg(Ctrl, 1, "CTRL 0 ignored once enabled");
    bus_write(Timeout, 9999); expect_reg(Timeout, 150, "TIMEOUT locked once enabled");

    // Kicks every 100 clocks keep it alive.
    for (int i = 0; i < 20; i++) begin bus_write(Kick, Key); idle(100); end
    check(fires == 1, "reset despite regular kicks");

    // Stop kicking: the reset starts TIMEOUT + 1 clocks after the last kick.
    bus_write(Kick, Key);
    wait_reset_done();
    check(fire_cyc == last_kick + 150 + 1,
          $sformatf("timeout reset at %0d, last kick %0d", fire_cyc, last_kick));
    check(last_low == 16, "timeout reset 16 clocks long");
    expect_reg(Cause, 1, "CAUSE timeout");
    expect_reg(Ctrl, 1, "still enabled after its own reset");
    r = 0; bus_read(Count, r);
    check(r <= 150 && r > 140, $sformatf("COUNT reloaded after the reset (%0d)", r));

    // PAUSE holds the count: no reset however long it lasts, and the full
    // TIMEOUT is left when it ends.
    bus_write(Kick, Key);
    k = fires;
    @(negedge clk); pause = 1'b1;
    idle(1000);
    check(fires == k, "reset while paused");
    bus_read(Count, r);
    check(r == 150, $sformatf("COUNT %0d while paused", r));
    pause = 1'b0;
    bus_write(Kick, Key);

    // A bad kick resets at once.
    f0 = cyc;
    bus_write(Kick, Key + 1);
    wait_reset_done();
    check(fire_cyc == f0 + 1, $sformatf("bad kick reset at %0d, expected %0d", fire_cyc, f0 + 1));
    expect_reg(Cause, 2, "CAUSE bad kick");

    // Writes during the reset are ignored, and a fault does not restart it.
    @(negedge clk); req = 1; we = 1; addr = Kick; wdata = 32'hBAD; @(negedge clk); req = 0; we = 0;
    k = fires;
    idle(3);
    @(negedge clk); req = 1; we = 1; addr = Kick; wdata = 32'hBAD;
    @(negedge clk); req = 0; we = 0; fault = 1;
    @(negedge clk); fault = 0;
    @(negedge clk); req = 1; we = 1; addr = Cause; wdata = Key; @(negedge clk); req = 0; we = 0;
    wait_reset_done();
    check(fires == k, "a bad kick or fault during a reset starts another one");
    check(last_low == 16, "reset not stretched by writes or faults during it");
    expect_reg(Cause, 2, "CAUSE clear ignored during the reset");

    // A fault while enabled wins over a timeout.
    pulse_fault();
    wait_reset_done();
    expect_reg(Cause, 3, "CAUSE fault while enabled");
    expect_reg(Resets, 5, "RESETS 5");

    // Random kicks, bad kicks and faults: the number of resets follows a
    // simple model of the rules (kicks before the deadline keep it alive).
    k = fires;
    begin
      int expected = 0;
      for (int i = 0; i < 400; i++) begin
        int c = $urandom_range(0, 19);
        if (c == 0) begin
          pulse_fault(); expected++; wait_reset_done();
        end else if (c == 1) begin
          bus_write(Kick, $urandom() | 32'h1); expected++; wait_reset_done();
        end else if (c < 4) begin
          idle(160); expected++; wait_reset_done();   // misses the deadline
        end else begin
          bus_write(Kick, Key); idle($urandom_range(0, 140));
        end
        // Kick right after each reset, as restarted firmware would.
        bus_write(Kick, Key);
      end
      check(fires - k == expected, $sformatf("random: %0d resets, expected %0d", fires - k, expected));
      check(lows == fires, $sformatf("every reset reached the SoC (%0d lows, %0d resets)", lows, fires));
      check(last_low == 16, "random: reset length");
    end
    expect_reg(Resets, (fires > 65535) ? 65535 : fires, "RESETS counts every reset");

    // Power-on reset disables it again.
    rst_n = 1'b0; idle(2); rst_n = 1'b1; idle(2);
    expect_reg(Ctrl, 0, "disabled after power-on reset");
    expect_reg(Resets, 0, "RESETS cleared by power-on reset");

    finish("tb_syswdt");
  end
endmodule

// Block test for the SEM controller interface (sem_if.sv). The testbench plays
// the controller: it drives the status pins, takes bytes from the monitor
// input when it chooses, and sends bytes back.
module tb_sem;
  localparam logic [31:0] Key = 32'h5AFE_C0DE;
  localparam logic [31:0] R = soc_pkg::SEM_BASE;
  localparam logic [31:0] Status = R + 'h00, Corr = R + 'h04, Uncorr = R + 'h08, Hb = R + 'h0C,
                          InjLo = R + 'h10, InjHi = R + 'h14, Inject = R + 'h18, MonTx = R + 'h1C,
                          MonRx = R + 'h20;

  logic clk = 1'b0, rst_n = 1'b0;
  always #10 clk = ~clk;

  logic        req = 0, we = 0;
  logic [3:0]  be = 0;
  logic [31:0] addr = 0, wdata = 0, rdata;
  logic        rvalid, err;
  assign err = 1'b0;
  `include "bus_tasks.svh"

  logic [7:0]  st = 0, txdata = 0;
  logic        txwrite = 0, rxread = 0;
  logic        strobe, txfull, rxempty, corr, uncorr;
  logic [39:0] iaddr;
  logic [7:0]  rxdata;

  sem_if dut (
    .clk_i(clk), .rst_ni(rst_n),
    .device_req_i(req), .device_addr_i(addr), .device_we_i(we), .device_be_i(be),
    .device_wdata_i(wdata), .device_rvalid_o(rvalid), .device_rdata_o(rdata),
    .status_i(st), .inject_strobe_o(strobe), .inject_address_o(iaddr),
    .monitor_txdata_i(txdata), .monitor_txwrite_i(txwrite), .monitor_txfull_o(txfull),
    .monitor_rxdata_o(rxdata), .monitor_rxread_i(rxread), .monitor_rxempty_o(rxempty),
    .correction_o(corr), .uncorrectable_o(uncorr)
  );

  int strobes = 0, corr_p = 0, uncorr_p = 0;
  logic [39:0] last_addr;
  always @(posedge clk) begin
    if (strobe) begin strobes++; last_addr = iaddr; end
    if (corr) corr_p++;
    if (uncorr) uncorr_p++;
  end

  task automatic idle(int n);
    repeat (n) @(negedge clk);
  endtask

  task automatic expect_reg(input logic [31:0] a, input logic [31:0] exp, input string what);
    logic [31:0] r;
    bus_read(a, r);
    check(r == exp, $sformatf("%s: read %h, expected %h", what, r, exp));
  endtask

  // The controller takes one byte from the monitor input.
  task automatic ctl_take(output logic [7:0] b, output bit ok);
    @(negedge clk);
    ok = !rxempty;
    b = rxdata;
    rxread = !rxempty;
    @(negedge clk);
    rxread = 0;
  endtask

  task automatic ctl_send(logic [7:0] b);
    @(negedge clk);
    txdata = b; txwrite = 1;
    @(negedge clk);
    txwrite = 0;
  endtask

  logic [31:0] r;
  logic [7:0] b;
  bit ok;
  string msg;

  initial begin
    idle(3);
    rst_n = 1;
    idle(2);
    expect_reg(Status, 0, "STATUS after reset");
    expect_reg(Corr, 0, "CORRECTIONS after reset");
    expect_reg(MonTx, 2, "MON_TX: empty, not full");
    expect_reg(MonRx, 0, "MON_RX: nothing to read");
    expect_reg(R + 'h24, 0, "unused offset");

    // Status pins are mirrored, two clocks late.
    for (int i = 0; i < 8; i++) begin
      st = 8'(1 << i);
      idle(3);
      expect_reg(Status, 32'(1 << i), $sformatf("STATUS bit %0d", i));
    end
    st = 0;
    idle(3);

    // Edges are counted once each, however long the pin stays high (one of
    // each was already made by the loop above).
    for (int i = 0; i < 5; i++) begin st[3] = 1; idle(7); st[3] = 0; idle(3); end
    for (int i = 0; i < 2; i++) begin st[7] = 1; idle(2); st[7] = 0; idle(3); end
    for (int i = 0; i < 9; i++) begin st[0] = 1; idle(1); st[0] = 0; idle(2); end
    expect_reg(Corr, 6, "CORRECTIONS");
    expect_reg(Uncorr, 3, "UNCORR");
    expect_reg(Hb, 10, "HEARTBEATS");
    check(corr_p == 6 && uncorr_p == 3, "correction / uncorrectable pulses");

    // Injection: the command goes out with a one-clock strobe, only with the key.
    bus_write(InjLo, 32'hDEAD_BEEF);
    bus_write(InjHi, 32'hFFFF_FFC0);
    expect_reg(InjHi, 32'hC0, "INJ_HI keeps 8 bits");
    bus_write(Inject, Key ^ 1);
    idle(3);
    check(strobes == 0, "strobe without the key");
    bus_write(Inject, Key);
    idle(3);
    check(strobes == 1, "one strobe");
    check(last_addr == 40'hC0_DEAD_BEEF, $sformatf("inject address %h", last_addr));
    expect_reg(Inject, 1, "commands sent");

    // Monitor input: bytes in order, dropped when full, taken when the
    // controller chooses.
    msg = "I\rN C000001234\r";
    for (int i = 0; i < 16; i++) bus_write(MonTx, 32'h100 | msg[i % msg.len()]);
    expect_reg(MonTx, 1, "MON_TX full after 16 bytes");
    bus_write(MonTx, 32'h58);  // dropped
    for (int i = 0; i < 16; i++) begin
      ctl_take(b, ok);
      check(ok && b == msg[i % msg.len()], $sformatf("monitor byte %0d: %h", i, b));
    end
    ctl_take(b, ok);
    check(!ok, "byte past the full FIFO reached the controller");
    expect_reg(MonTx, 2, "MON_TX empty again");

    // Monitor output: bytes in order with VALID, nothing when empty; when
    // firmware does not read, the controller sees full.
    for (int i = 0; i < 5; i++) ctl_send(8'h41 + 8'(i));
    for (int i = 0; i < 5; i++) expect_reg(MonRx, 32'h100 | (32'h41 + i), $sformatf("MON_RX byte %0d", i));
    expect_reg(MonRx, 0, "MON_RX empty");
    for (int i = 0; i < 16; i++) ctl_send(8'(i));
    @(negedge clk);
    check(txfull, "txfull not raised with 16 bytes waiting");
    ctl_send(8'hEE);  // dropped
    for (int i = 0; i < 16; i++) expect_reg(MonRx, 32'h100 | i, $sformatf("MON_RX after full, byte %0d", i));
    expect_reg(MonRx, 0, "byte sent while full was dropped");

    // Random traffic both ways, with a model of each FIFO.
    begin
      logic [7:0] to_ctl[$], to_fw[$];
      for (int k = 0; k < 20000; k++) begin
        int c = $urandom_range(0, 3);
        if (c == 0) begin
          logic [7:0] v = $urandom();
          bus_write(MonTx, 32'(v));
          if (to_ctl.size() < 16) to_ctl.push_back(v);
        end else if (c == 1) begin
          ctl_take(b, ok);
          check(ok == (to_ctl.size() != 0), "random: monitor input empty flag");
          if (ok) check(b == to_ctl.pop_front(), "random: monitor input byte");
        end else if (c == 2) begin
          logic [7:0] v = $urandom();
          bit full = to_fw.size() == 16;
          ctl_send(v);
          if (!full) to_fw.push_back(v);
        end else begin
          bus_read(MonRx, r);
          if (to_fw.size() == 0) check(r == 0, "random: MON_RX valid with nothing sent");
          else check(r == (32'h100 | to_fw.pop_front()), "random: MON_RX byte");
        end
      end
    end

    finish("tb_sem");
  end
endmodule

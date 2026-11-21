// Block test for the error counters at FDIR_BASE. The main instance has the
// SoC's 32-bit counters; a second one with 4-bit counters, on the same
// inputs, checks saturation.
module tb_errcnt;
  logic        clk = 1'b0, rst_n = 1'b0;
  logic        req = 1'b0, we = 1'b0;
  logic [3:0]  be = '0;
  logic [31:0] addr = '0, wdata = '0;
  logic        rvalid, err;
  logic [31:0] rdata;

  assign err = 1'b0;

  always #10 clk = ~clk;

  `include "bus_tasks.svh"

  localparam int unsigned N = 8;
  localparam logic [31:0] Base = soc_pkg::FDIR_BASE;
  localparam logic [31:0] Key  = 32'h5AFE_C0DE;
  localparam logic [31:0] Level = Base + 'h40, Seen = Base + 'h44, Clear = Base + 'h48;

  logic [N-1:0] ev = '0;

  err_counters #(.Events(N)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .device_req_i(req), .device_addr_i(addr), .device_we_i(we), .device_be_i(be),
    .device_wdata_i(wdata), .device_rvalid_o(rvalid), .device_rdata_o(rdata),
    .event_i(ev)
  );

  err_counters #(.Events(N), .CountWidth(4)) dut4 (
    .clk_i(clk), .rst_ni(rst_n),
    .device_req_i(req), .device_addr_i(addr), .device_we_i(we), .device_be_i(be),
    .device_wdata_i(wdata), .device_rvalid_o(), .device_rdata_o(),
    .event_i(ev)
  );

  // Model: rising edges per input since the last clear, sampled like the DUT.
  longint      m_count [N];
  logic [N-1:0] m_prev = '0, m_seen = '0;
  logic [31:0]  snap;
  always @(posedge clk) begin
    if (!rst_n) begin
      for (int n = 0; n < N; n++) m_count[n] = 0;
      m_prev = '0; m_seen = '0;
    end else begin
      for (int n = 0; n < N; n++) begin
        check(dut.count_q[n] == 32'(m_count[n]), $sformatf("count %0d: %0d, model %0d", n, dut.count_q[n], m_count[n]));
        check(dut4.count_q[n] == 4'(m_count[n] > 15 ? 15 : m_count[n]), $sformatf("4-bit count %0d saturates", n));
      end
      if (req && !we) begin
        snap = '0;
        if (addr == Level)     snap = 32'(ev);
        else if (addr == Seen) snap = 32'(m_seen);
        else if (addr >= Base && addr < Base + 4 * N && addr[1:0] == 0) snap = 32'(m_count[(addr - Base) / 4]);
      end
      if (req && we && addr == Clear && wdata == Key) begin
        for (int n = 0; n < N; n++) m_count[n] = 0;
        m_seen = '0;
      end
      for (int n = 0; n < N; n++) if (ev[n] && !m_prev[n]) begin m_count[n]++; m_seen[n] = 1; end
      m_prev = ev;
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

  task automatic pulse(input int n, input int len = 1);
    @(negedge clk); ev[n] = 1'b1; idle(len); ev[n] = 1'b0;
  endtask

  logic [31:0] r;

  initial begin
    idle(3);
    rst_n = 1'b1;
    idle(2);

    for (int n = 0; n < N; n++) expect_reg(Base + 4 * n, 0, $sformatf("COUNT%0d after reset", n));
    expect_reg(Seen, 0, "SEEN after reset");
    expect_reg(Level, 0, "LEVEL after reset");
    expect_reg(Base + 'h4C, 0, "CONFIG (0 in this build)");
    expect_reg(Base + 'h50, 0, "unused offset");
    expect_reg(Base + 'h20, 0, "offset past the counters");

    // Each input counts only itself; a long pulse counts once.
    pulse(3);
    expect_reg(Base + 'hC, 1, "one pulse counts 1");
    pulse(3, 50);
    expect_reg(Base + 'hC, 2, "a 50-clock pulse counts once");
    for (int n = 0; n < N; n++) if (n != 3) check(dut.count_q[n] == 0, "other counters unchanged");
    expect_reg(Seen, 32'h08, "SEEN shows input 3");
    // A level that stays high counts once and shows in LEVEL.
    @(negedge clk); ev[6] = 1'b1;
    idle(20);
    expect_reg(Level, 32'h40, "LEVEL shows the held input");
    expect_reg(Base + 'h18, 1, "held level counts once");
    ev[6] = 1'b0;
    // Back-to-back pulses one clock apart count separately.
    for (int i = 0; i < 5; i++) begin @(negedge clk); ev[0] = 1; @(negedge clk); ev[0] = 0; end
    expect_reg(Base, 5, "pulses one clock apart");

    // Writes other than the key to CLEAR, and writes to counters, do nothing.
    bus_write(Clear, Key ^ 1);
    bus_write(Base, 0);
    bus_write(Seen, 0);
    expect_reg(Base, 5, "wrong key or counter write leaves the count");
    bus_write(Clear, Key);
    for (int n = 0; n < N; n++) expect_reg(Base + 4 * n, 0, $sformatf("COUNT%0d cleared", n));
    expect_reg(Seen, 0, "SEEN cleared");

    // An event in the same clock as the clear is counted after it.
    @(negedge clk); req = 1; we = 1; addr = Clear; wdata = Key; ev[2] = 1;
    @(negedge clk); req = 0; we = 0; ev[2] = 0;
    expect_reg(Base + 8, 1, "event during the clear counted");
    expect_reg(Seen, 32'h04, "and seen");

    // 4-bit instance saturates at 15 and stays there.
    for (int i = 0; i < 40; i++) pulse(5);
    check(dut4.count_q[5] == 15, "4-bit counter saturated at 15");
    expect_reg(Base + 'h14, 40, "32-bit counter carries on");

    // Random inputs and reads, checked against the model every clock.
    for (int i = 0; i < 30000; i++) begin
      int k = $urandom_range(0, 9);
      @(negedge clk);
      ev = ev ^ N'($urandom_range(0, 255) & $urandom_range(0, 255));
      if (k == 0) begin
        bus_read(Base + 4 * $urandom_range(0, N + 2), r);
        check(r == snap, $sformatf("random read %h, model %h", r, snap));
      end else if (k == 1 && $urandom_range(0, 30) == 0) begin
        bus_write(Clear, Key);
      end else if (k == 2) begin
        bus_read($urandom_range(0, 1) ? Level : Seen, r);
        check(r == snap, $sformatf("random LEVEL/SEEN %h, model %h", r, snap));
      end
    end

    // Power-on reset clears everything.
    ev = '0;
    rst_n = 1'b0; idle(2); rst_n = 1'b1; idle(2);
    expect_reg(Base, 0, "COUNT0 after power-on reset");

    finish("tb_errcnt");
  end
endmodule

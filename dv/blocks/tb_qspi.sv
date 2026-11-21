// Block test for the QSPI weight streamer at QSPI_BASE, against the S25FL128S
// model. The model starts with CR1 QUAD clear, as a new part does, so the
// test also sets it the way firmware would (write enable, write registers).
module tb_qspi;
  logic        clk = 1'b0, rst_n = 1'b0;
  logic        req = 1'b0, we = 1'b0;
  logic [3:0]  be = '0;
  logic [31:0] addr = '0, wdata = '0;
  logic        rvalid, err;
  logic [31:0] rdata;

  assign err = 1'b0;  // the streamer has no err output

  always #10 clk = ~clk;

  `include "bus_tasks.svh"

  localparam logic [31:0] Base = soc_pkg::QSPI_BASE;
  localparam logic [31:0] Ctrl = Base + 'h00, Cmd = Base + 'h04, Addr = Base + 'h08,
                          Len = Base + 'h0C, Div = Base + 'h10, TxData = Base + 'h14,
                          Status = Base + 'h18, Data = Base + 'h1C, Remain = Base + 'h20;
  localparam logic [31:0] CmdRead  = 32'h0000_0103, CmdFast = 32'h0000_810B,
                          CmdQuad  = 32'h0000_836B, CmdId   = 32'h0000_009F,
                          CmdSr1   = 32'h0000_0005, CmdCr1  = 32'h0000_0035,
                          CmdWren  = 32'h0000_0006, CmdWrr  = 32'h0002_0001;
  localparam int Depth = 16, Wake = 8;

  logic       sck, cs_n;
  logic [3:0] m_dq, m_oe, f_dq, f_oe, dq;

  // Board pull-ups on all four lines.
  for (genvar i = 0; i < 4; i++) begin : g_dq
    assign dq[i] = m_oe[i] ? m_dq[i] : f_oe[i] ? f_dq[i] : 1'b1;
  end

  qspi_stream #(.FifoDepth(Depth), .WakeClocks(Wake)) dut (
    .clk_i          (clk),
    .rst_ni         (rst_n),
    .device_req_i   (req),
    .device_addr_i  (addr),
    .device_we_i    (we),
    .device_be_i    (be),
    .device_wdata_i (wdata),
    .device_rvalid_o(rvalid),
    .device_rdata_o (rdata),
    .sck_o          (sck),
    .cs_no          (cs_n),
    .dq_o           (m_dq),
    .dq_oe_o        (m_oe),
    .dq_i           (dq)
  );

  qspi_flash_model #(.QuadInit(1'b0)) flash (
    .rst_ni (rst_n),
    .sck_i  (sck),
    .cs_ni  (cs_n),
    .dq_i   (dq),
    .dq_o   (f_dq),
    .dq_oe_o(f_oe)
  );

  function automatic logic [7:0] byte_at(input logic [23:0] a);
    return (a[7:0] * 8'h1D) ^ a[15:8] ^ {a[19:16], a[23:20]} ^ 8'hA5;
  endfunction

  // Pin checks on every clock.
  logic       sck_q = 1'b0, cs_n_q = 1'b1, dq0_q = 1'b0;
  int         high_len = 0, wake_clocks = 0, cur_div = 1;
  always @(posedge clk) begin
    sck_q  <= sck;
    cs_n_q <= cs_n;
    dq0_q  <= m_dq[0];
    if (rst_n) begin
      check((m_oe & f_oe) == 4'b0, $sformatf("bus contention: streamer %b, flash %b", m_oe, f_oe));
      if (cs_n_q && !cs_n) check(!sck, "SCK high when CS fell (not mode 0)");
      if (!cs_n && sck && sck_q && m_oe[0]) check(m_dq[0] == dq0_q, "DQ0 changed while SCK high");
      if (sck) high_len <= (sck_q ? high_len : 0) + 1;
      // An ABORT may cut a high phase short, but only as CS rises.
      if (sck_q && !sck && !cs_n) check(high_len == cur_div + 1,
                               $sformatf("SCK high for %0d clocks, DIV %0d", high_len, cur_div));
      if (cs_n && sck && !sck_q) wake_clocks <= wake_clocks + 1;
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

  task automatic wait_idle();
    logic [31:0] r;
    int t = 0;
    do begin
      bus_read(Ctrl, r);
      t++;
    end while (r[0] && t < 100000);
    check(!r[0], "streamer still busy");
  endtask

  task automatic set_div(input int d);
    bus_write(Div, d);
    cur_div = d;
  endtask

  task automatic start(input logic [31:0] cmd, input logic [23:0] a, input int n);
    bus_write(Cmd, cmd);
    bus_write(Addr, {8'b0, a});
    bus_write(Len, n);
    bus_write(Ctrl, 1);
  endtask

  // Drain n bytes starting at flash address a (or from exp[] when given),
  // waiting gap clocks between reads to vary the back-pressure.
  task automatic drain(input logic [23:0] a, input int n, input int gap, input string what);
    logic [31:0] r, exp_w;
    int got = 0, t = 0;
    while (got < n && t < 200000) begin
      bus_read(Status, r);
      if (r[12:8] != 0) begin
        bus_read(Data, r);
        exp_w = '0;
        for (int i = 0; i < 4; i++)
          if (got + i < n) exp_w[i*8 +: 8] = byte_at(a + 24'(got + i));
        check(r == exp_w, $sformatf("%s: word at +%0d read %h, expected %h", what, got, r, exp_w));
        got += 4;
        if (gap > 0) idle(gap);
      end
      t++;
    end
    check(got >= n, $sformatf("%s: only %0d of %0d bytes arrived", what, got, n));
    wait_idle();
    bus_read(Status, r);
    check(r[3:0] == 4'b0010 && r[12:8] == 0, $sformatf("%s: STATUS %h after drain", what, r));
  endtask

  task automatic read_small(input logic [31:0] cmd, input int n, output logic [31:0] w);
    logic [31:0] r;
    start(cmd, '0, n);
    wait_idle();
    bus_read(Status, r);
    check(r[1] && r[12:8] == 1, $sformatf("STATUS %h after a %0d-byte command", r, n));
    bus_read(Data, w);
  endtask

  logic [31:0] r, w;
  int          seed = 7;

  initial begin
    idle(3);
    rst_n = 1'b1;

    // Reset: busy while the wake clocks go out with CS high.
    bus_read(Status, r);
    check(r[0], "not busy during the wake clocks");
    wait_idle();
    check(wake_clocks == Wake, $sformatf("%0d wake clocks, expected %0d", wake_clocks, Wake));
    check(cs_n, "CS low after wake");
    expect_reg(Cmd, CmdFast, "CMD after reset");
    expect_reg(Div, 1, "DIV after reset");
    expect_reg(Status, 0, "STATUS after wake");
    expect_reg(Base + 'h24, 0, "unused offset");

    // Identification and status registers.
    read_small(CmdId, 3, w);
    check(w == 32'h0018_2001, $sformatf("ID read %h, expected 00182001", w));
    read_small(CmdCr1, 1, w);
    check(w == 32'h0, $sformatf("CR1 read %h, expected 0", w));

    // Underflow: DATA read while empty returns 0 and is flagged.
    expect_reg(Data, 0, "DATA when empty");
    bus_read(Status, r);
    check(r[2], "UNDERFLOW not set");

    // Single-line reads at several clock rates, including partial words.
    for (int d = 0; d < 4; d++) begin
      set_div(d);
      start(CmdFast, 24'h12_3456 + 24'(d * 64), 37);
      bus_read(Status, r);
      check(!r[2], "UNDERFLOW not cleared by START");
      drain(24'h12_3456 + 24'(d * 64), 37, 0, $sformatf("fast read, DIV %0d", d));
    end
    set_div(1);
    start(CmdRead, 24'h00_00FE, 9);
    drain(24'h00_00FE, 9, 0, "plain read");

    // Quad read before QUAD is set: the flash ignores it, the lines float high.
    start(CmdQuad, 24'h00_0100, 4);
    wait_idle();
    expect_reg(Data, 32'hFFFF_FFFF, "quad read with QUAD clear");

    // Set QUAD the way firmware does: write enable, then SR1 = 0, CR1 = 0x02.
    start(CmdWren, '0, 0);
    wait_idle();
    bus_read(Status, r);
    check(r[1] && r[12:8] == 0, "command-only transfer did not finish cleanly");
    bus_write(TxData, 32'h0000_0200);
    expect_reg(TxData, 32'h0000_0200, "TXDATA");
    start(CmdWrr, '0, 0);
    wait_idle();
    read_small(CmdCr1, 1, w);
    check(w == 32'h2, $sformatf("CR1 after write %h, expected 2", w));
    read_small(CmdSr1, 1, w);
    check(w == 32'h0, $sformatf("SR1 after write %h, expected 0", w));

    // Quad reads, across the top of the address space (the flash wraps).
    for (int d = 0; d < 3; d++) begin
      set_div(d);
      start(CmdQuad, 24'hFF_FFF0, 64);
      drain(24'hFF_FFF0, 64, 0, $sformatf("quad read, DIV %0d", d));
    end

    // Back-pressure: with nobody reading, the FIFO fills and the clock stops.
    set_div(0);
    start(CmdQuad, 24'h04_0000, 200);
    idle(400);
    bus_read(Status, r);
    check(r[0] && !r[1] && r[12:8] == Depth, $sformatf("STATUS %h with a full FIFO", r));
    bus_read(Remain, r);
    w = r;
    idle(300);
    expect_reg(Remain, w, "REMAIN moved while the FIFO was full");
    check(!sck && !cs_n, "clock not parked low with CS low while full");
    // Registers cannot change mid-transfer, and START is ignored.
    bus_write(Cmd, CmdId);
    bus_write(Len, 1);
    bus_write(Ctrl, 1);
    expect_reg(Cmd, CmdQuad, "CMD written while busy");
    expect_reg(Len, 200, "LEN written while busy");
    drain(24'h04_0000, 200, 3, "quad read with back-pressure");

    // Abort mid-transfer.
    set_div(2);
    start(CmdFast, 24'h00_1000, 4000);
    idle(500);
    bus_write(Ctrl, 2);
    idle(1);
    check(cs_n, "CS still low after ABORT");
    wait_idle();
    bus_read(Status, r);
    check(r[3] && !r[1] && r[12:8] == 0, $sformatf("STATUS %h after ABORT", r));
    start(CmdQuad, 24'h00_2000, 12);
    drain(24'h00_2000, 12, 0, "read after ABORT");

    // Random transfers.
    for (int i = 0; i < 300; i++) begin
      logic [23:0] a;
      int n, d, q, g;
      a = 24'($urandom(seed + i));
      n = 1 + $urandom_range(0, 69);
      d = $urandom_range(0, 3);
      q = $urandom_range(0, 2);
      g = $urandom_range(0, 1) * $urandom_range(0, 40);
      set_div(d);
      start(q == 0 ? CmdFast : q == 1 ? CmdQuad : CmdRead, a, n);
      drain(a, n, g, $sformatf("random %0d", i));
    end

    finish("tb_qspi");
  end

  initial begin
    #200ms;
    $display("FAIL tb_qspi: timeout");
    $finish;
  end
endmodule

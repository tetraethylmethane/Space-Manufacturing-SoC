// Block test for the ECC RAM and scrubber (ram_ecc.sv). A 256-word RAM so
// the power-on pass and scrub passes are quick. Bit flips are made by writing
// straight into the data and check RAMs; a model tracks each word's value and
// how many of its stored bits are flipped (0, 1 or 2; never more).
//
// Built a second time as tb_ramecc_banked (TB_RAMECC_BANKED defined): 768
// words in three banks of 256, as the data RAM is built (ram_2p_banked.sv).
`ifdef TB_RAMECC_BANKED
`define TB_RAMECC_NAME tb_ramecc_banked
`else
`define TB_RAMECC_NAME tb_ramecc
`endif
module `TB_RAMECC_NAME;
`ifdef TB_RAMECC_BANKED
  localparam int unsigned Depth = 768;
  localparam int unsigned BankWords = 256;
`else
  localparam int unsigned Depth = 256;
  localparam int unsigned BankWords = 0;
`endif
  localparam logic [31:0] Key = 32'h5AFE_C0DE;
  localparam logic [31:0] R = soc_pkg::SCRUB_BASE;
  localparam logic [31:0] Ctrl = R + 'h00, Interval = R + 'h04, SAddr = R + 'h08, Passes = R + 'h0C,
                          Fixed = R + 'h10, Corr = R + 'h14, Uncorr = R + 'h18, Last = R + 'h1C,
                          Status = R + 'h20, InjAddr = R + 'h24, InjData = R + 'h28,
                          InjCheck = R + 'h2C, Inject = R + 'h30;

  logic clk = 1'b0, rst_n = 1'b0;
  always #10 clk = ~clk;

  // Port A (memory) signals; the register port shares the bus tasks.
  logic        a_req = 0, a_we = 0;
  logic [3:0]  a_be = 0;
  logic [31:0] a_addr = 0, a_wdata = 0;
  logic        a_rvalid, a_err, hold, init_done;
  logic [31:0] a_rdata;
  logic [6:0]  a_rintg;
  logic        b_req = 0;
  logic [31:0] b_addr = 0, b_rdata;
  logic [6:0]  b_rintg;
  logic        b_err, ce, ue;

  // Register port, driven by bus_tasks.svh.
  logic        req = 0, we = 0;
  logic [3:0]  be = 0;
  logic [31:0] addr = 0, wdata = 0, rdata;
  logic        rvalid, err;
  assign err = 1'b0;

  `include "bus_tasks.svh"

  ram_ecc #(.Depth(Depth), .BankWords(BankWords), .DefaultInterval(32'd4)) dut (
    .clk_i(clk), .rst_ni(rst_n),
    .a_req_i(a_req), .a_we_i(a_we), .a_be_i(a_be), .a_addr_i(a_addr), .a_wdata_i(a_wdata),
    .a_rvalid_o(a_rvalid), .a_rdata_o(a_rdata), .a_rintg_o(a_rintg), .a_err_o(a_err),
    .hold_o(hold), .init_done_o(init_done),
    .b_req_i(b_req), .b_addr_i(b_addr), .b_rdata_o(b_rdata), .b_rintg_o(b_rintg), .b_err_o(b_err),
    .reg_req_i(req), .reg_addr_i(addr), .reg_we_i(we), .reg_be_i(be), .reg_wdata_i(wdata),
    .reg_rvalid_o(rvalid), .reg_rdata_o(rdata),
    .ce_o(ce), .ue_o(ue)
  );

  // ---------------------------------------------------------------- model ---
  logic [31:0] m_val [Depth];
  int          m_flips [Depth];   // number of stored bits flipped
  logic [38:0] m_mask  [Depth];   // which ones

  // The inverted Hsiao 39/32 encoder (prim_secded_inv_39_32_enc).
  function automatic logic [38:0] enc(logic [31:0] d);
    logic [38:0] cw;
    cw = 39'(d);
    cw[32] = ^(cw & 39'h002606BD25);
    cw[33] = ^(cw & 39'h00DEBA8050);
    cw[34] = ^(cw & 39'h00413D89AA);
    cw[35] = ^(cw & 39'h0031234ED1);
    cw[36] = ^(cw & 39'h00C2C1323B);
    cw[37] = ^(cw & 39'h002DCC624C);
    cw[38] = ^(cw & 39'h0098505586);
    return cw ^ 39'h2A00000000;
  endfunction

  // Backdoor access to the stored data and check bits of word i.
`ifdef TB_RAMECC_BANKED
  function automatic logic [31:0] raw_data(int i);
    case (i / BankWords)
      0:       return dut.u_ram.gen_banked.g_bank[0].u_impl_generic.mem[i % BankWords];
      1:       return dut.u_ram.gen_banked.g_bank[1].u_impl_generic.mem[i % BankWords];
      default: return dut.u_ram.gen_banked.g_bank[2].u_impl_generic.mem[i % BankWords];
    endcase
  endfunction
  function automatic logic [6:0] raw_check(int i);
    case (i / BankWords)
      0:       return dut.g_check.u_check.gen_banked.g_bank[0].u_impl_generic.mem[i % BankWords];
      1:       return dut.g_check.u_check.gen_banked.g_bank[1].u_impl_generic.mem[i % BankWords];
      default: return dut.g_check.u_check.gen_banked.g_bank[2].u_impl_generic.mem[i % BankWords];
    endcase
  endfunction
  task automatic set_data(int i, logic [31:0] v);
    case (i / BankWords)
      0:       dut.u_ram.gen_banked.g_bank[0].u_impl_generic.mem[i % BankWords] = v;
      1:       dut.u_ram.gen_banked.g_bank[1].u_impl_generic.mem[i % BankWords] = v;
      default: dut.u_ram.gen_banked.g_bank[2].u_impl_generic.mem[i % BankWords] = v;
    endcase
  endtask
  task automatic set_check(int i, logic [6:0] v);
    case (i / BankWords)
      0:       dut.g_check.u_check.gen_banked.g_bank[0].u_impl_generic.mem[i % BankWords] = v;
      1:       dut.g_check.u_check.gen_banked.g_bank[1].u_impl_generic.mem[i % BankWords] = v;
      default: dut.g_check.u_check.gen_banked.g_bank[2].u_impl_generic.mem[i % BankWords] = v;
    endcase
  endtask
`else
  function automatic logic [31:0] raw_data(int i);
    return dut.u_ram.gen_generic.u_impl_generic.mem[i];
  endfunction
  function automatic logic [6:0] raw_check(int i);
    return dut.g_check.u_check.gen_generic.u_impl_generic.mem[i];
  endfunction
  task automatic set_data(int i, logic [31:0] v);
    dut.u_ram.gen_generic.u_impl_generic.mem[i] = v;
  endtask
  task automatic set_check(int i, logic [6:0] v);
    dut.g_check.u_check.gen_generic.u_impl_generic.mem[i] = v;
  endtask
`endif

  // Flip one stored bit of word i: bit 0-31 data, 32-38 check.
  task automatic flip(int i, int b);
    if (b < 32) set_data(i, raw_data(i) ^ (32'd1 << b));
    else        set_check(i, raw_check(i) ^ (7'd1 << (b - 32)));
    m_mask[i][b] = ~m_mask[i][b];
    m_flips[i] = $countones(m_mask[i]);
  endtask

  // Is word i stored as the clean codeword of its model value?
  function automatic bit clean(int i);
    return raw_data(i) == m_val[i] && raw_check(i) == enc(m_val[i]) >> 32;
  endfunction

  // Any write of a fresh codeword (full store, merged store, scrub write
  // back) clears the word's flips. The injector's raw write is not one.
  int scrub_wbs = 0;
  always @(posedge clk) if (rst_n && dut.init_done_q && dut.p_req && dut.p_we && !dut.do_inj_wb) begin
    m_flips[dut.p_addr] = 0;
    m_mask[dut.p_addr] = '0;
    if (dut.do_scrub_wb) scrub_wbs++;
  end

  // Events, counted every clock.
  int ce_clocks = 0, ue_clocks = 0;
  always @(posedge clk) if (rst_n) begin
    if (ce) ce_clocks++;
    if (ue) ue_clocks++;
  end

  // --------------------------------------------------------------- port A ---
  task automatic a_access(input bit w, input int i, input logic [3:0] bmask, input logic [31:0] d,
                          output logic [31:0] r, output logic e);
    @(negedge clk);
    while (hold) @(negedge clk);
    a_req = 1; a_we = w; a_be = bmask; a_addr = 32'(i * 4); a_wdata = d;
    @(negedge clk);
    a_req = 0; a_we = 0;
    check(a_rvalid, "port A: no rvalid one clock after the request");
    r = a_rdata;
    e = a_err;
  endtask

  // Read word i and check it against the model.
  task automatic a_read_check(int i, string what);
    logic [31:0] r;
    logic e;
    a_access(0, i, 4'hF, 0, r, e);
    if (m_flips[i] >= 2) begin
      check(e, $sformatf("%s: word %0d with two flips read without err", what, i));
    end else begin
      check(!e, $sformatf("%s: err on word %0d (%0d flips)", what, i, m_flips[i]));
      check(r == m_val[i], $sformatf("%s: word %0d read %h, model %h", what, i, r, m_val[i]));
      check({a_rintg, r} == enc(r),
            $sformatf("%s: integrity bits of word %0d do not match the data", what, i));
    end
  endtask

  task automatic a_write(int i, logic [3:0] bmask, logic [31:0] d);
    logic [31:0] r;
    logic e;
    bit refuse = bmask != 4'hF && m_flips[i] >= 2;
    a_access(1, i, bmask, d, r, e);
    check(e == refuse, $sformatf("write to word %0d (be %b, %0d flips): err %b", i, bmask, m_flips[i], e));
    if (!refuse) begin
      for (int k = 0; k < 4; k++) if (bmask[k]) m_val[i][8*k +: 8] = d[8*k +: 8];
    end
  endtask

  // --------------------------------------------------------------- port B ---
  task automatic b_read_check(int i, string what);
    @(negedge clk);
    b_req = 1; b_addr = 32'(i * 4);
    @(negedge clk);
    b_req = 0;
    if (m_flips[i] >= 2) check(b_err, $sformatf("%s: fetch of word %0d with two flips, no err", what, i));
    else begin
      check(!b_err, $sformatf("%s: fetch err on word %0d", what, i));
      check(b_rdata == m_val[i], $sformatf("%s: fetch word %0d read %h, model %h", what, i, b_rdata, m_val[i]));
    end
  endtask

  // A request every clock the bus would let through (hold low), as the core
  // can issue them; each response is checked the clock after.
  task automatic stream(int nops);
    bit pend = 0, pw = 0, perr = 0;
    int pi = 0;
    logic [31:0] pexp = 0;
    int k = 0;
    while (k < nops || pend) begin
      @(negedge clk);
      if (pend) begin
        check(a_rvalid, "stream: no rvalid");
        check(a_err == perr, $sformatf("stream: word %0d %s err %b, expected %b", pi, pw ? "write" : "read", a_err, perr));
        if (!pw && !perr) check(a_rdata == pexp, $sformatf("stream: word %0d read %h, model %h", pi, a_rdata, pexp));
        pend = 0;
      end
      a_req = 0; a_we = 0;
      if (k < nops && !hold) begin
        int c = $urandom_range(0, 99);
        logic [3:0] bm = c < 40 ? 4'($urandom_range(1, 14)) : 4'hF;
        logic [31:0] d = $urandom();
        pi = $urandom_range(0, 15);   // a few words, so accesses collide
        pw = c < 60;
        a_req = 1; a_we = pw; a_be = bm; a_addr = 32'(pi * 4); a_wdata = d;
        if (pw) begin
          perr = bm != 4'hF && m_flips[pi] >= 2;
          if (!perr) for (int b = 0; b < 4; b++) if (bm[b]) m_val[pi][8*b +: 8] = d[8*b +: 8];
        end else begin
          perr = m_flips[pi] >= 2;
          pexp = m_val[pi];
        end
        pend = 1;
        k++;
      end
    end
    a_req = 0; a_we = 0;
  endtask

  task automatic expect_reg(input logic [31:0] a, input logic [31:0] exp, input string what);
    logic [31:0] r;
    bus_read(a, r);
    check(r == exp, $sformatf("%s: read %h, expected %h", what, r, exp));
  endtask

  task automatic idle(int n);
    repeat (n) @(negedge clk);
  endtask

  logic [31:0] r, c0, f0;
  logic e;
  int t0, n;

  initial begin
    // Whatever the RAM holds at power-on; the check RAM is garbage.
    for (int i = 0; i < Depth; i++) begin
      m_val[i] = $urandom();
      m_flips[i] = 0;
      m_mask[i] = '0;
      set_data(i, m_val[i]);
      set_check(i, 7'($urandom()));
    end
    idle(3);
    rst_n = 1;
    // Power-on pass: one clock per word, holding the bus meanwhile.
    t0 = 0;
    while (!init_done) begin
      check(hold, "hold low during the power-on pass");
      @(negedge clk);
      t0++;
    end
    check(t0 >= Depth && t0 <= Depth + 3, $sformatf("power-on pass took %0d clocks", t0));
    for (int i = 0; i < Depth; i++) check(clean(i), $sformatf("word %0d not encoded by the power-on pass", i));
    expect_reg(Status, 1, "STATUS after the power-on pass");
    expect_reg(Ctrl, 1, "CTRL after reset: scrubbing on");
    expect_reg(Interval, 4, "INTERVAL after reset");
    expect_reg(Corr, 0, "no corrections after the power-on pass");
    expect_reg(R + 'h34, 0, "unused offset");

    // Reads, full and partial writes, every byte mask.
    for (int i = 0; i < 16; i++) a_read_check(i, "first read");
    for (int bm = 0; bm < 16; bm++) begin
      a_write(20 + bm, 4'(bm), $urandom());
      a_read_check(20 + bm, $sformatf("after write with be %b", bm));
    end
    // Back-to-back partial stores: each holds the bus for one clock.
    for (int i = 0; i < 8; i++) a_write(40, 4'(1 << (i % 4)), $urandom());
    a_read_check(40, "after back-to-back partial stores");
    for (int i = 0; i < 4; i++) b_read_check(20 + i, "fetch");

    // A single flip in data or check bits is corrected on both ports and
    // counted, and the stored word is left for the scrubber.
    bus_write(Ctrl, 0);  // scrubber off for now
    bus_read(Corr, c0);
    flip(50, 5);   a_read_check(50, "data-bit flip");
    flip(51, 35);  a_read_check(51, "check-bit flip");
    flip(52, 31);  b_read_check(52, "data-bit flip on fetch");
    expect_reg(Corr, c0 + 3, "three corrections counted");
    expect_reg(Last, 32'h8000_0000 | 52, "LAST: word 52, correctable");
    check(!clean(50), "word 50 changed by a read (only the scrubber writes back)");

    // A partial store onto a single-flip word merges with the corrected word.
    flip(53, 2);
    a_write(53, 4'b0010, 32'h0000_AB00);
    a_read_check(53, "partial store onto a flipped word");
    check(clean(53), "word 53 not rewritten clean by the merged store");

    // Two flips: reads and fetches error, a partial store is refused and
    // changes nothing, a full store repairs the word.
    bus_read(Uncorr, f0);
    flip(60, 1); flip(60, 17);
    a_read_check(60, "two flips");
    b_read_check(60, "two flips on fetch");
    a_write(60, 4'b0001, 32'h55);
    check(m_flips[60] == 2, "refused partial store rewrote the word");
    expect_reg(Uncorr, f0 + 3, "three uncorrectable errors counted");
    expect_reg(Last, 32'hC000_0000 | 60, "LAST: word 60, uncorrectable");
    a_write(60, 4'hF, 32'h1234_5678);
    a_read_check(60, "full store repairs a double flip");

    // Scrubber: on, it fixes every single-flip word within a pass and counts
    // it; it leaves a double-flip word alone and counts it once per pass.
    flip(61, 9); flip(61, 33);
    bus_read(Fixed, f0);
    bus_write(Interval, 0);
    bus_write(Ctrl, 1);
    bus_read(Passes, r);
    n = r;
    while (r < n + 2) begin idle(50); bus_read(Passes, r); end
    for (int i = 50; i < 53; i++) check(clean(i), $sformatf("scrubber did not fix word %0d", i));
    expect_reg(Fixed, f0 + 3, "FIXED counts the three words written back");
    check(m_flips[61] == 2, "scrubber rewrote an uncorrectable word");
    a_write(61, 4'hF, 32'hCAFE_F00D);

    // The scrubber yields to the bus: with port A busy every clock, the
    // scrub address does not move.
    bus_read(SAddr, f0);
    for (int i = 0; i < 40; i++) begin
      @(negedge clk);
      a_req = 1; a_we = 0; a_be = 4'hF; a_addr = 32'(($urandom() % Depth) * 4);
    end
    @(negedge clk); a_req = 0;
    bus_read(SAddr, r);
    check(r - f0 <= 3, $sformatf("scrubber advanced %0d words while the bus was busy", r - f0));

    // With the bus busy half the time, a word whose write-back is blocked is
    // read again, so one full pass fixes every flipped word.
    for (int i = 100; i < 120; i++) flip(i, $urandom_range(0, 38));
    bus_read(Fixed, f0);
    bus_read(Passes, r);
    n = r;
    begin
      int p = n;
      while (p < n + 2) begin
        @(negedge clk);
        a_req = $urandom_range(0, 1); a_we = 0; a_be = 4'hF; a_addr = 32'(($urandom() % 64) * 4);
        p = dut.passes_q;
      end
    end
    @(negedge clk); a_req = 0;
    for (int i = 100; i < 120; i++) check(clean(i), $sformatf("word %0d not fixed in a pass with a busy bus", i));
    expect_reg(Fixed, f0 + 20, "FIXED after a pass with a busy bus");

    // INTERVAL paces it.
    bus_write(Interval, 1000);
    bus_read(SAddr, f0);
    idle(5000);
    bus_read(SAddr, r);
    check(r - f0 >= 4 && r - f0 <= 6, $sformatf("INTERVAL 1000: %0d words in 5000 clocks", r - f0));

    // Injection hook: flips stored bits without re-encoding.
    bus_write(Ctrl, 0);
    bus_write(InjAddr, 70); bus_write(InjData, 32'h0000_0100); bus_write(InjCheck, 0);
    bus_write(Inject, Key ^ 1);
    idle(5);
    check(clean(70), "INJECT without the key flipped a bit");
    bus_write(Inject, Key);
    idle(5);
    m_flips[70] = 1; m_mask[70] = 39'h100;
    check(!clean(70) && raw_data(70) == (m_val[70] ^ 32'h100), "INJECT did not flip data bit 8");
    expect_reg(Inject, 0, "INJECT pending cleared");
    a_read_check(70, "injected single flip");
    bus_write(InjAddr, 71); bus_write(InjData, 32'h8000_0001); bus_write(Inject, Key);
    idle(5);
    m_flips[71] = 2; m_mask[71] = 39'h8000_0001;
    a_read_check(71, "injected double flip");
    a_write(71, 4'hF, 32'h0);

    // LOCK: CTRL and INTERVAL frozen.
    bus_write(Interval, 0);
    bus_write(Ctrl, 3);
    bus_write(Ctrl, 0);
    bus_write(Interval, 7);
    expect_reg(Ctrl, 3, "CTRL locked");
    expect_reg(Interval, 0, "INTERVAL locked");

    // Back to back, with the hold clock after each partial store.
    for (int i = 0; i < 16; i++) if (m_flips[i] == 1) a_write(i, 4'hF, $urandom());
    stream(5000);
    for (int i = 0; i < 16; i++) a_read_check(i, "after the stream");

    // Random: reads, writes, partial writes and fetches, back to back,
    // with single and double flips appearing at random; the scrubber runs.
    for (int k = 0; k < 40000; k++) begin
      int i = $urandom_range(0, Depth - 1);
      int c = $urandom_range(0, 99);
      if (c < 3 && m_flips[i] < 2) begin
        int b;
        do b = $urandom_range(0, 38); while (m_mask[i][b]);
        flip(i, b);
      end
      else if (c < 35) a_read_check(i, "random read");
      else if (c < 55) a_write(i, 4'hF, $urandom());
      else if (c < 80) a_write(i, 4'($urandom_range(1, 14)), $urandom());
      else if (c < 95) b_read_check(i, "random fetch");
      else idle($urandom_range(1, 30));
    end
    check(scrub_wbs > 100, $sformatf("random run: scrubber wrote back only %0d words", scrub_wbs));
    check(ce_clocks > 100 && ue_clocks > 10, $sformatf("random run: %0d ce, %0d ue clocks", ce_clocks, ue_clocks));

    // A second power-on reset re-encodes whatever is stored. Let the last
    // access finish first: a partial store writes the clock after its
    // response, and a reset then would drop the write the model has made.
    idle(2);
    rst_n = 0; idle(2); rst_n = 1;
    while (!init_done) @(negedge clk);
    for (int i = 0; i < Depth; i++) begin
      if (m_flips[i] != 0) begin
        m_val[i] = raw_data(i);
        m_flips[i] = 0;
        m_mask[i] = '0;
      end
    end
    for (int i = 0; i < Depth; i++) check(clean(i), $sformatf("word %0d not re-encoded", i));

    finish(`"`TB_RAMECC_NAME`");
  end
endmodule

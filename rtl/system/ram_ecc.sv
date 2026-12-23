// Main RAM with SECDED ECC and a scrubber; registers at soc_pkg::SCRUB_BASE.
//
// Each 32-bit word is stored with 7 check bits (Hsiao 39/32, the inverted
// code Ibex uses, so the check bits can go straight to Ibex's integrity
// inputs). Data and check bits are in separate RAMs, so the data RAM keeps
// its place in the hierarchy (u_ram.u_ram) for the simulator's loader.
//
// Port A is the data bus, port B the instruction fetch (read only). Both
// correct single-bit errors on the way out and report double-bit errors as
// an error response (a load, store or fetch access fault). A store of less
// than a word is a read-modify-write: the old word is read with the request,
// and the merged word written the next clock, during which hold_o stops new
// bus requests. A partial store onto an uncorrectable word is refused with an
// error response instead.
//
// At power-on the check bits are not valid, so before anything else the
// block walks the RAM once and writes the check bits for whatever it holds
// (the image loaded into the bitstream, or by the simulator): init_done_o
// stays low for one clock per word, and the SoC holds the core in reset until
// then. The same happens only on a power-on reset, never on a SoC reset.
//
// The scrubber reads one word every INTERVAL idle clocks of port A and writes
// a corrected word back, so single-bit errors are removed before a second
// one makes them uncorrectable. It only uses clocks the bus leaves free.
//
// Registers, 32-bit accesses:
//   +0x00 CTRL       rw  [0] SCRUB enable (reset 1), [1] LOCK: once set,
//                        CTRL and INTERVAL ignore writes until power-on
//   +0x04 INTERVAL   rw  idle clocks between scrub reads; reset 255
//   +0x08 ADDR       r   next word the scrubber reads
//   +0x0C PASSES     r   complete passes over the RAM
//   +0x10 FIXED      r   words the scrubber corrected and wrote back
//   +0x14 CORRECTED  r   single-bit errors corrected on bus and fetch reads
//   +0x18 UNCORR     r   double-bit errors found (any read, scrubber too)
//   +0x1C LAST       r   [31] valid, [30] uncorrectable, [Aw-1:0] word of the
//                        last error found
//   +0x20 STATUS     r   [0] INIT_DONE
//   +0x24 INJ_ADDR   rw  word to corrupt (test hook, InjectEn builds only)
//   +0x28 INJ_DATA   rw  data bits to flip
//   +0x2C INJ_CHECK  rw  [6:0] check bits to flip
//   +0x30 INJECT     w   write Key to flip those bits in the stored word
//                        (raw, without re-encoding); r [0] pending
// Counters saturate. Other offsets read 0.
//
// With Ecc = 0 (the baseline build) it is a plain RAM: byte writes go
// straight in, there is no check RAM, scrubber or power-on pass, hold_o and
// the error outputs stay low, and the registers read 0 except INIT_DONE.
module ram_ecc #(
  parameter bit          Ecc             = 1'b1,
  parameter int unsigned Depth           = 32768,
  // 0: one array (Depth a power of two). Otherwise banks of BankWords words,
  // so a depth that is not a power of two takes only the tiles it needs
  // (ram_2p_banked.sv). Accesses at or beyond Depth must not reach the block.
  parameter int unsigned BankWords       = 0,
  parameter              MemInitFile     = "",
  parameter logic [31:0] Key             = 32'h5AFE_C0DE,
  parameter logic [31:0] DefaultInterval = 32'd255,
  parameter bit          InjectEn        = 1'b1,
  parameter int unsigned RegAddr         = 12,
  localparam int unsigned Aw             = $clog2(Depth)
) (
  input  logic clk_i,
  input  logic rst_ni,   // power-on reset

  // Port A: data bus.
  input  logic        a_req_i,
  input  logic        a_we_i,
  input  logic [3:0]  a_be_i,
  input  logic [31:0] a_addr_i,
  input  logic [31:0] a_wdata_i,
  output logic        a_rvalid_o,
  output logic [31:0] a_rdata_o,
  output logic [6:0]  a_rintg_o,
  output logic        a_err_o,
  output logic        hold_o,
  output logic        init_done_o,

  // Port B: instruction fetch.
  input  logic        b_req_i,
  input  logic [31:0] b_addr_i,
  output logic [31:0] b_rdata_o,
  output logic [6:0]  b_rintg_o,
  output logic        b_err_o,

  // Registers.
  input  logic        reg_req_i,
  input  logic [31:0] reg_addr_i,
  input  logic        reg_we_i,
  input  logic [3:0]  reg_be_i,
  input  logic [31:0] reg_wdata_i,
  output logic        reg_rvalid_o,
  output logic [31:0] reg_rdata_o,

  output logic        ce_o,   // a single-bit error was corrected this clock
  output logic        ue_o    // a double-bit error was found this clock
);

  localparam logic [RegAddr-1:0] CtrlReg     = RegAddr'('h00);
  localparam logic [RegAddr-1:0] IntervalReg = RegAddr'('h04);
  localparam logic [RegAddr-1:0] AddrReg     = RegAddr'('h08);
  localparam logic [RegAddr-1:0] PassesReg   = RegAddr'('h0C);
  localparam logic [RegAddr-1:0] FixedReg    = RegAddr'('h10);
  localparam logic [RegAddr-1:0] CorrReg     = RegAddr'('h14);
  localparam logic [RegAddr-1:0] UncorrReg   = RegAddr'('h18);
  localparam logic [RegAddr-1:0] LastReg     = RegAddr'('h1C);
  localparam logic [RegAddr-1:0] StatusReg   = RegAddr'('h20);
  localparam logic [RegAddr-1:0] InjAddrReg  = RegAddr'('h24);
  localparam logic [RegAddr-1:0] InjDataReg  = RegAddr'('h28);
  localparam logic [RegAddr-1:0] InjCheckReg = RegAddr'('h2C);
  localparam logic [RegAddr-1:0] InjectReg   = RegAddr'('h30);

  // What the port A read of the previous clock was for.
  typedef enum logic [2:0] {RdNone, RdCore, RdRmw, RdScrub, RdInj} rd_e;

  // ------------------------------------------------------------ storage ---
  logic          p_req, p_we;
  logic [Aw-1:0] p_addr;
  logic [31:0]   p_wdata, p_rdata;
  logic [31:0]   p_wmask;
  logic [6:0]    p_wcheck, p_rcheck;
  logic [31:0]   b_raw;
  logic [6:0]    b_rcheck;
  logic [Aw-1:0] b_idx;
  assign b_idx = b_addr_i[Aw+1:2];

  // During initialisation the check RAM is written one clock behind the data
  // RAM read, at its own address.
  logic          init_done_q, init_wr_q;
  logic [Aw-1:0] init_idx_q, init_wr_idx_q;
  logic          c_req, c_we;
  logic [Aw-1:0] c_addr;

  ram_2p_banked #(
    .Width          (32),
    .Depth          (Depth),
    .DataBitsPerMask(8),
    .BankWords      (BankWords),
    .MemInitFile    (MemInitFile)
  ) u_ram (
    .clk_i    (clk_i),
    .a_req_i  (p_req),
    .a_write_i(p_we),
    .a_addr_i (p_addr),
    .a_wdata_i(p_wdata),
    .a_wmask_i(p_wmask),
    .a_rdata_o(p_rdata),
    .b_req_i  (b_req_i),
    .b_write_i(1'b0),
    .b_addr_i (b_idx),
    .b_wdata_i('0),
    .b_wmask_i('0),
    .b_rdata_o(b_raw)
  );

  if (Ecc) begin : g_check
  ram_2p_banked #(
    .Width          (7),
    .Depth          (Depth),
    .DataBitsPerMask(7),
    .BankWords      (BankWords)
  ) u_check (
    .clk_i    (clk_i),
    .a_req_i  (c_req),
    .a_write_i(c_we),
    .a_addr_i (c_addr),
    .a_wdata_i(p_wcheck),
    .a_wmask_i('1),
    .a_rdata_o(p_rcheck),
    .b_req_i  (b_req_i),
    .b_write_i(1'b0),
    .b_addr_i (b_idx),
    .b_wdata_i('0),
    .b_wmask_i('0),
    .b_rdata_o(b_rcheck)
  );
  end else begin : g_no_check
    assign p_rcheck = '0;
    assign b_rcheck = '0;
    logic unused_check;
    assign unused_check = ^{c_req, c_we, c_addr, p_wcheck};
  end

  // ------------------------------------------------------------- decode ---
  logic [31:0] a_fix, b_fix, wr_data, a_dec, b_dec;
  logic [6:0]  a_syn, b_syn, a_fix_check, b_fix_check;
  logic [1:0]  a_e, b_e, a_derr, b_derr;
  logic [38:0] wr_cw;

  prim_secded_inv_39_32_dec u_dec_a (.data_i({p_rcheck, p_rdata}), .data_o(a_dec), .syndrome_o(a_syn), .err_o(a_derr));
  prim_secded_inv_39_32_dec u_dec_b (.data_i({b_rcheck, b_raw}),   .data_o(b_dec), .syndrome_o(b_syn), .err_o(b_derr));
  prim_secded_inv_39_32_enc u_enc   (.data_i(wr_data), .data_o(wr_cw));
  assign a_fix = Ecc ? a_dec : p_rdata;
  assign b_fix = Ecc ? b_dec : b_raw;
  assign a_e   = Ecc ? a_derr : 2'b00;
  assign b_e   = Ecc ? b_derr : 2'b00;

  // A single error in a check bit has a one-hot syndrome; fix it as well, so
  // the check bits passed on match the corrected data.
  assign a_fix_check = p_rcheck ^ ((a_e[0] && $onehot(a_syn)) ? a_syn : 7'h0);
  assign b_fix_check = b_rcheck ^ ((b_e[0] && $onehot(b_syn)) ? b_syn : 7'h0);

  // ------------------------------------------------------------ control ---
  rd_e           rd_q;
  logic [Aw-1:0] rd_addr_q;
  logic [3:0]    rmw_be_q;
  logic [31:0]   rmw_wdata_q;
  logic          b_rd_q;
  logic [Aw-1:0] b_idx_q;   // fetch address of last clock, for LAST
  always_ff @(posedge clk_i) if (b_req_i) b_idx_q <= b_idx;

  logic          scrub_en_q, lock_q, inj_pend_q;
  logic [31:0]   interval_q, idle_q;
  logic [Aw-1:0] scrub_addr_q, inj_addr_q;
  logic [31:0]   inj_data_q, passes_q, fixed_q, corr_q, uncorr_q;
  logic [6:0]    inj_check_q;
  logic [31:0]   last_q;

  // Without ECC every store goes straight in, with its byte mask.
  logic          a_word;
  logic [Aw-1:0] a_idx;
  assign a_word  = !Ecc || &a_be_i;
  for (genvar k = 0; k < 4; k++) begin : g_wmask
    assign p_wmask[8*k +: 8] = {8{Ecc || a_be_i[k]}};
  end
  assign a_idx  = a_addr_i[Aw+1:2];

  // Outcome of last clock's read.
  logic rd_single, rd_double;
  assign rd_single = rd_q != RdNone && a_e[0];
  assign rd_double = rd_q != RdNone && a_e[1];

  // This clock's use of port A, in priority order.
  logic do_rmw_wr, do_scrub_wb, do_inj_wb, do_core, do_inj_rd, do_scrub_rd;
  logic port_free;
  assign do_rmw_wr   = init_done_q && rd_q == RdRmw && !a_e[1];
  assign port_free   = init_done_q && rd_q != RdRmw && !a_req_i;
  assign do_scrub_wb = port_free && rd_q == RdScrub && a_e[0];
  assign do_inj_wb   = port_free && rd_q == RdInj;
  assign do_core     = init_done_q && rd_q != RdRmw && a_req_i;
  assign do_inj_rd   = Ecc && port_free && !do_scrub_wb && !do_inj_wb && inj_pend_q && rd_q != RdInj;
  // Not in the clock that evaluates the previous scrub read: whether the
  // address moves on is decided there, and a read issued alongside it would
  // use the old address, so a word whose write-back was blocked would be
  // skipped instead of read again (with INTERVAL 0, where reads could
  // otherwise come every clock).
  assign do_scrub_rd = Ecc && port_free && !do_scrub_wb && !do_inj_wb && !do_inj_rd && scrub_en_q &&
                       rd_q != RdScrub && idle_q >= interval_q;

  always_comb begin
    p_req   = 1'b0;
    p_we    = 1'b0;
    p_addr  = a_idx;
    wr_data = a_wdata_i;
    p_wcheck = wr_cw[38:32];
    if (!init_done_q) begin
      p_req  = 1'b1;
      p_addr = init_idx_q;
      wr_data = p_rdata;
    end else if (do_rmw_wr) begin
      p_req   = 1'b1;
      p_we    = 1'b1;
      p_addr  = rd_addr_q;
      for (int i = 0; i < 4; i++) begin
        wr_data[8*i +: 8] = rmw_be_q[i] ? rmw_wdata_q[8*i +: 8] : a_fix[8*i +: 8];
      end
    end else if (do_scrub_wb) begin
      p_req   = 1'b1;
      p_we    = 1'b1;
      p_addr  = rd_addr_q;
      wr_data = a_fix;
    end else if (do_inj_wb) begin
      // Raw: flip the stored bits without re-encoding.
      p_req    = 1'b1;
      p_we     = 1'b1;
      p_addr   = rd_addr_q;
      wr_data  = p_rdata ^ inj_data_q;
      p_wcheck = p_rcheck ^ inj_check_q;
    end else if (do_core) begin
      p_req  = 1'b1;
      p_we   = a_we_i && a_word;
      p_addr = a_idx;
    end else if (do_inj_rd) begin
      p_req  = 1'b1;
      p_addr = inj_addr_q;
    end else if (do_scrub_rd) begin
      p_req  = 1'b1;
      p_addr = scrub_addr_q;
    end
    p_wdata = wr_data;
  end

  // Check RAM: follows port A, except during initialisation.
  always_comb begin
    if (!init_done_q) begin
      c_req  = init_wr_q;
      c_we   = init_wr_q;
      c_addr = init_wr_idx_q;
    end else begin
      c_req  = p_req;
      c_we   = p_we;
      c_addr = p_addr;
    end
  end

  assign hold_o      = !init_done_q || rd_q == RdRmw;
  assign init_done_o = init_done_q;

  // ----------------------------------------------------------- bus side ---
  logic reg_wr;
  logic [RegAddr-1:0] reg_a;
  assign reg_a  = reg_addr_i[RegAddr-1:0];
  assign reg_wr = reg_req_i && reg_we_i;

  logic [1:0] corr_inc;
  assign corr_inc = 2'(rd_single && (rd_q == RdCore || rd_q == RdRmw)) + 2'(b_rd_q && b_e[0]);
  logic uncorr_now;
  assign uncorr_now = (rd_double && rd_q != RdInj) || (b_rd_q && b_e[1]);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      init_done_q   <= !Ecc;
      init_idx_q    <= '0;
      init_wr_q     <= 1'b0;
      init_wr_idx_q <= '0;
      rd_q          <= RdNone;
      rd_addr_q     <= '0;
      rmw_be_q      <= '0;
      rmw_wdata_q   <= '0;
      b_rd_q        <= 1'b0;
      a_rvalid_o    <= 1'b0;
      scrub_en_q    <= Ecc;
      lock_q        <= 1'b0;
      interval_q    <= DefaultInterval;
      idle_q        <= '0;
      scrub_addr_q  <= '0;
      passes_q      <= '0;
      fixed_q       <= '0;
      corr_q        <= '0;
      uncorr_q      <= '0;
      last_q        <= '0;
      inj_pend_q    <= 1'b0;
      inj_addr_q    <= '0;
      inj_data_q    <= '0;
      inj_check_q   <= '0;
    end else begin
      // Power-on pass: read word i, write its check bits the clock after.
      if (!init_done_q) begin
        init_wr_q     <= 1'b1;
        init_wr_idx_q <= init_idx_q;
        if (init_idx_q != Aw'(Depth - 1)) init_idx_q <= init_idx_q + 1'b1;
        if (init_wr_q && init_wr_idx_q == Aw'(Depth - 1)) begin
          init_done_q <= 1'b1;
          init_wr_q   <= 1'b0;
        end
      end

      a_rvalid_o <= do_core;
      b_rd_q     <= b_req_i && init_done_q;

      // What this clock's read is for.
      rd_q <= RdNone;
      if (do_core && !(a_we_i && a_word)) begin
        rd_q        <= a_we_i ? RdRmw : RdCore;
        rd_addr_q   <= a_idx;
        rmw_be_q    <= a_be_i;
        rmw_wdata_q <= a_wdata_i;
      end else if (do_inj_rd) begin
        rd_q      <= RdInj;
        rd_addr_q <= inj_addr_q;
      end else if (do_scrub_rd) begin
        rd_q      <= RdScrub;
        rd_addr_q <= scrub_addr_q;
      end

      // Scrubber pacing: count idle clocks, restart on each scrub read.
      if (do_scrub_rd)                          idle_q <= '0;
      else if (port_free && idle_q != '1)       idle_q <= idle_q + 32'd1;

      // Scrubber result. A correctable word not written back (port busy) is
      // read again; anything else moves on.
      if (rd_q == RdScrub && !(a_e[0] && !do_scrub_wb)) begin
        if (scrub_addr_q == Aw'(Depth - 1)) begin
          scrub_addr_q <= '0;
          if (passes_q != '1) passes_q <= passes_q + 32'd1;
        end else begin
          scrub_addr_q <= scrub_addr_q + 1'b1;
        end
      end
      if (do_scrub_wb && fixed_q != '1) fixed_q <= fixed_q + 32'd1;
      if (corr_inc != 2'd0) corr_q <= (corr_q > 32'hFFFF_FFFD) ? '1 : corr_q + 32'(corr_inc);
      if (uncorr_now && uncorr_q != '1) uncorr_q <= uncorr_q + 32'd1;
      if ((rd_single || rd_double) && rd_q != RdInj) begin
        last_q <= {1'b1, rd_double, 30'(rd_addr_q)};
      end else if (b_rd_q && b_e != 2'b00) begin
        last_q <= {1'b1, b_e[1], 30'(b_idx_q)};
      end
      if (do_inj_wb) inj_pend_q <= 1'b0;

      // Registers.
      if (reg_wr) begin
        if (!lock_q && reg_a == CtrlReg) begin
          scrub_en_q <= reg_wdata_i[0];
          lock_q     <= reg_wdata_i[1];
        end
        if (!lock_q && reg_a == IntervalReg) interval_q <= reg_wdata_i;
        if (InjectEn) begin
          if (reg_a == InjAddrReg)  inj_addr_q  <= reg_wdata_i[Aw-1:0];
          if (reg_a == InjDataReg)  inj_data_q  <= reg_wdata_i;
          if (reg_a == InjCheckReg) inj_check_q <= reg_wdata_i[6:0];
          if (reg_a == InjectReg && reg_wdata_i == Key) inj_pend_q <= 1'b1;
        end
      end
    end
  end

  assign a_rdata_o = a_fix;
  assign a_rintg_o = a_fix_check;
  assign a_err_o   = a_rvalid_o && (rd_q == RdCore || rd_q == RdRmw) && a_e[1];
  assign b_rdata_o = b_fix;
  assign b_rintg_o = b_fix_check;
  assign b_err_o   = b_rd_q && b_e[1];
  assign ce_o      = corr_inc != 2'd0 || do_scrub_wb;
  assign ue_o      = uncorr_now;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      reg_rvalid_o <= 1'b0;
      reg_rdata_o  <= '0;
    end else begin
      reg_rvalid_o <= reg_req_i;
      reg_rdata_o  <= '0;
      if (reg_req_i && !reg_we_i) begin
        case (reg_a)
          CtrlReg:     reg_rdata_o <= {30'b0, lock_q, scrub_en_q};
          IntervalReg: reg_rdata_o <= interval_q;
          AddrReg:     reg_rdata_o <= 32'(scrub_addr_q);
          PassesReg:   reg_rdata_o <= passes_q;
          FixedReg:    reg_rdata_o <= fixed_q;
          CorrReg:     reg_rdata_o <= corr_q;
          UncorrReg:   reg_rdata_o <= uncorr_q;
          LastReg:     reg_rdata_o <= last_q;
          StatusReg:   reg_rdata_o <= {31'b0, init_done_q};
          InjAddrReg:  reg_rdata_o <= InjectEn ? 32'(inj_addr_q) : '0;
          InjDataReg:  reg_rdata_o <= InjectEn ? inj_data_q : '0;
          InjCheckReg: reg_rdata_o <= InjectEn ? {25'b0, inj_check_q} : '0;
          InjectReg:   reg_rdata_o <= {31'b0, inj_pend_q};
          default:     reg_rdata_o <= '0;
        endcase
      end
    end
  end

  logic unused;
  assign unused = ^{a_addr_i[31:Aw+2], a_addr_i[1:0], b_addr_i[31:Aw+2], b_addr_i[1:0],
                    reg_addr_i[31:RegAddr], reg_be_i, wr_cw[31:0]};

endmodule

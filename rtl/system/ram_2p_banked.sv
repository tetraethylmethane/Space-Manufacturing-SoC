// Two-port RAM, a drop-in for prim_ram_2p (generic implementation), that can
// be built from banks when the depth is not a power of two.
//
// Vivado builds a RAM with a non-power-of-two depth as if it had the next
// power of two: the 75 KiB frame buffer took 32 tiles as one array and 19 as
// banks. With BankWords = 0, or a depth of one bank or less, this is the
// generic RAM under the same instance path as prim_ram_2p
// (gen_generic.u_impl_generic), so the simulator's loader and the fault
// injector still find it. Otherwise Depth is split into banks of BankWords
// words (a power of two); the last bank holds the remainder, rounded up to a
// power of two.
//
// Reads behave as in the generic RAM: read data changes only on a read and
// holds its value otherwise. An address at or beyond Depth reaches no bank:
// a write does nothing and a read returns zero.
module ram_2p_banked #(
  parameter  int unsigned Width           = 32,
  parameter  int unsigned Depth           = 128,
  parameter  int unsigned DataBitsPerMask = 1,
  parameter  int unsigned BankWords       = 0,
  parameter               MemInitFile     = "",
  localparam int unsigned Aw              = $clog2(Depth)
) (
  input  logic             clk_i,

  input  logic             a_req_i,
  input  logic             a_write_i,
  input  logic [Aw-1:0]    a_addr_i,
  input  logic [Width-1:0] a_wdata_i,
  input  logic [Width-1:0] a_wmask_i,
  output logic [Width-1:0] a_rdata_o,

  input  logic             b_req_i,
  input  logic             b_write_i,
  input  logic [Aw-1:0]    b_addr_i,
  input  logic [Width-1:0] b_wdata_i,
  input  logic [Width-1:0] b_wmask_i,
  output logic [Width-1:0] b_rdata_o
);

  if (BankWords == 0 || Depth <= BankWords) begin : gen_generic
    prim_generic_ram_2p #(
      .Width          (Width),
      .Depth          (Depth),
      .DataBitsPerMask(DataBitsPerMask),
      .MemInitFile    (MemInitFile)
    ) u_impl_generic (
      .clk_a_i  (clk_i),
      .clk_b_i  (clk_i),
      .cfg_i    ('0),
      .a_req_i  (a_req_i),
      .a_write_i(a_write_i),
      .a_addr_i (a_addr_i),
      .a_wdata_i(a_wdata_i),
      .a_wmask_i(a_wmask_i),
      .a_rdata_o(a_rdata_o),
      .b_req_i  (b_req_i),
      .b_write_i(b_write_i),
      .b_addr_i (b_addr_i),
      .b_wdata_i(b_wdata_i),
      .b_wmask_i(b_wmask_i),
      .b_rdata_o(b_rdata_o)
    );
  end else begin : gen_banked
    localparam int unsigned Bw       = $clog2(BankWords);
    localparam int unsigned Banks    = (Depth + BankWords - 1) / BankWords;
    localparam int unsigned LastBank = Depth - (Banks - 1) * BankWords;
    localparam int unsigned Sw       = Aw - Bw;

    // An initialisation file would have to be split per bank; nothing needs
    // one yet.
    if (MemInitFile != "") begin : gen_no_init
      $error("ram_2p_banked: MemInitFile is not supported with banks");
    end

    logic [Sw-1:0]    a_sel, b_sel, a_sel_q, b_sel_q;
    logic             a_hit_q, b_hit_q;
    logic [Width-1:0] a_bank_rdata [Banks];
    logic [Width-1:0] b_bank_rdata [Banks];
    assign a_sel = a_addr_i[Aw-1:Bw];
    assign b_sel = b_addr_i[Aw-1:Bw];

    for (genvar k = 0; k < Banks; k++) begin : g_bank
      localparam int unsigned Words = (k == Banks - 1) ? 2 ** $clog2(LastBank) : BankWords;
      localparam int unsigned Kw    = $clog2(Words);
      prim_generic_ram_2p #(
        .Width          (Width),
        .Depth          (Words),
        .DataBitsPerMask(DataBitsPerMask)
      ) u_impl_generic (
        .clk_a_i  (clk_i),
        .clk_b_i  (clk_i),
        .cfg_i    ('0),
        .a_req_i  (a_req_i && a_sel == Sw'(k)),
        .a_write_i(a_write_i),
        .a_addr_i (a_addr_i[Kw-1:0]),
        .a_wdata_i(a_wdata_i),
        .a_wmask_i(a_wmask_i),
        .a_rdata_o(a_bank_rdata[k]),
        .b_req_i  (b_req_i && b_sel == Sw'(k)),
        .b_write_i(b_write_i),
        .b_addr_i (b_addr_i[Kw-1:0]),
        .b_wdata_i(b_wdata_i),
        .b_wmask_i(b_wmask_i),
        .b_rdata_o(b_bank_rdata[k])
      );
    end

    // Remember which bank the last read went to.
    always_ff @(posedge clk_i) begin
      if (a_req_i && !a_write_i) begin
        a_sel_q <= a_sel;
        a_hit_q <= 32'(a_sel) < Banks;
      end
      if (b_req_i && !b_write_i) begin
        b_sel_q <= b_sel;
        b_hit_q <= 32'(b_sel) < Banks;
      end
    end

    always_comb begin
      a_rdata_o = '0;
      b_rdata_o = '0;
      for (int k = 0; k < Banks; k++) begin
        if (a_hit_q && a_sel_q == Sw'(k)) a_rdata_o = a_bank_rdata[k];
        if (b_hit_q && b_sel_q == Sw'(k)) b_rdata_o = b_bank_rdata[k];
      end
    end
  end

endmodule

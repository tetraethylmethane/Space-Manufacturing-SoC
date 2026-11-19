// XADC interface at soc_pkg::XADC_BASE: on-chip temperature and supplies.
//
// The XADC runs its own sequencer continuously. This block reads its status
// registers over the DRP port, one after another, into shadow registers, so
// a bus read always answers in one cycle with the latest sample.
//
// Registers, read-only (writes are ignored, other offsets read 0):
//   +0x00 TEMP     die temperature    } raw XADC values: the 12-bit code
//   +0x04 VCCINT   core supply        } is in bits [15:4].
//   +0x08 VCCAUX   auxiliary supply   } temp (C) = code * 503.975 / 4096 - 273.15
//   +0x0C VCCBRAM  block RAM supply   } supply (V) = code * 3 / 4096
//   +0x10 VPVN     dedicated analogue input VP-VN, 0 to 1 V (code / 4096)
//   +0x14 FLAGS    XADC flag register (alarms, over-temperature)
//   +0x18 SCANS    number of complete passes over the registers above
//   +0x40 + 4n     auxiliary input VAUXn (0 to 1 V, code / 4096), for each n
//                  set in AuxMask; other aux offsets read 0
//
// The board's potentiometer (R181, 0 to 1.0 V) is wired to VP/VN.
// AuxMask must match the XADC's sequencer setting (INIT_49) and the pins.
//
// The DRP side connects to the XADC primitive on the FPGA and to a model in
// simulation (see ibex_demo_system.sv).
module xadc_host #(
  parameter int unsigned AddrWidth = 32,
  parameter int unsigned DataWidth = 32,
  parameter int unsigned RegAddr   = 12,
  parameter logic [15:0] AuxMask   = 16'h0000
) (
  input  logic clk_i,
  input  logic rst_ni,

  input  logic                 device_req_i,
  input  logic [AddrWidth-1:0] device_addr_i,
  input  logic                 device_we_i,
  input  logic [3:0]           device_be_i,
  input  logic [DataWidth-1:0] device_wdata_i,
  output logic                 device_rvalid_o,
  output logic [DataWidth-1:0] device_rdata_o,

  // DRP, clocked by clk_i. Reads only.
  output logic        drp_en_o,
  output logic [6:0]  drp_addr_o,
  input  logic        drp_rdy_i,
  input  logic [15:0] drp_do_i
);

  localparam int NumBase = 6;
  localparam int NumAux  = $countones(AuxMask);
  localparam int NumRegs = NumBase + NumAux;
  localparam int IdxW    = $clog2(NumRegs);

  typedef logic [6:0]      addr_list_t [NumRegs];
  typedef logic [IdxW-1:0] slot_list_t [16];

  // DRP addresses in polling order: the six status registers in bus order,
  // then each enabled aux channel (DRP 0x10 + n).
  function automatic addr_list_t make_addrs();
    addr_list_t a;
    int k = NumBase;
    a[0] = 7'h00; a[1] = 7'h01; a[2] = 7'h02; a[3] = 7'h06; a[4] = 7'h03; a[5] = 7'h3F;
    for (int n = 0; n < 16; n++) if (AuxMask[n]) begin a[k] = 7'(32'h10 + n); k++; end
    return a;
  endfunction

  // Shadow slot of each aux channel (unused for channels not in AuxMask).
  function automatic slot_list_t make_slots();
    slot_list_t s;
    int k = NumBase;
    for (int n = 0; n < 16; n++) begin
      s[n] = IdxW'(k);
      if (AuxMask[n]) k++;
    end
    return s;
  endfunction

  localparam addr_list_t DrpAddr = make_addrs();
  localparam slot_list_t AuxSlot = make_slots();

  logic [15:0]     shadow_q [NumRegs];
  logic [31:0]     scans_q;
  logic [IdxW-1:0] idx_q;
  logic        wait_q, den_q;
  logic [4:0]  start_q;

  // Poll: issue one DRP read, wait for DRDY, store it, move on.
  // DEN is a registered pulse, so it is never high in reset: a read latched
  // by the XADC during reset would answer late and shift every later result
  // into the next register. The first read also waits a few clocks after
  // reset so the XADC is out of its own reset.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      idx_q    <= '0;
      wait_q   <= 1'b0;
      den_q    <= 1'b0;
      start_q  <= '0;
      scans_q  <= '0;
      shadow_q <= '{default: '0};
    end else if (!(&start_q)) begin
      start_q <= start_q + 5'd1;
    end else if (!wait_q) begin
      den_q  <= 1'b1;
      wait_q <= 1'b1;
    end else if (den_q) begin
      den_q <= 1'b0;
    end else if (drp_rdy_i) begin
      shadow_q[idx_q] <= drp_do_i;
      wait_q          <= 1'b0;
      if (idx_q == IdxW'(NumRegs - 1)) begin
        idx_q   <= '0;
        scans_q <= scans_q + 32'd1;
      end else begin
        idx_q <= idx_q + 1'b1;
      end
    end
  end

  assign drp_en_o   = den_q;  // one-cycle pulse starts each read
  assign drp_addr_o = DrpAddr[idx_q];

  logic [RegAddr-1:0] reg_addr;
  logic [RegAddr-3:0] word;
  assign reg_addr = device_addr_i[RegAddr-1:0];
  assign word     = reg_addr[RegAddr-1:2];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      device_rvalid_o <= 1'b0;
      device_rdata_o  <= '0;
    end else begin
      device_rvalid_o <= device_req_i;
      device_rdata_o  <= '0;
      if (device_req_i && !device_we_i) begin
        if (word < (RegAddr-2)'(NumBase)) begin
          device_rdata_o <= {16'h0, shadow_q[IdxW'(word)]};
        end else if (word == (RegAddr-2)'(NumBase)) begin
          device_rdata_o <= scans_q;
        end else if (word[RegAddr-3:4] == (RegAddr-6)'(1) && AuxMask[word[3:0]]) begin
          device_rdata_o <= {16'h0, shadow_q[AuxSlot[word[3:0]]]};
        end
      end
    end
  end

  logic [AddrWidth-1-RegAddr:0] unused_device_addr;
  logic [1:0]                   unused_reg_addr;
  logic [3:0]                   unused_device_be;
  logic [DataWidth-1:0]         unused_device_wdata;

  assign unused_device_addr  = device_addr_i[AddrWidth-1:RegAddr];
  assign unused_reg_addr     = reg_addr[1:0];
  assign unused_device_be    = device_be_i;
  assign unused_device_wdata = device_wdata_i;

endmodule

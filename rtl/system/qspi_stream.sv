// QSPI weight streamer at soc_pkg::QSPI_BASE.
//
// Streams bytes from the board's SPI flash (S25FL128S, 16 MiB) into a word
// FIFO that firmware drains, so model weights can be read layer by layer
// without being held in RAM. One generic command engine covers the reads and
// the few housekeeping commands firmware needs:
//
//   CS low, OP (8 clocks on DQ0), optional 24-bit ADDR, TXLEN bytes from
//   TXDATA, DUMMY clocks, then LEN bytes in on DQ1 (single) or DQ0-3 (quad),
//   CS high.
//
// Typical commands (S25FL128S):
//   quad output read  CMD 0x0000_836B  (0x6B, address, 8 dummy, quad data;
//                                       needs the flash's QUAD bit, CR1[1])
//   fast read         CMD 0x0000_810B  (0x0B, address, 8 dummy; reset value)
//   read ID           CMD 0x0000_009F, LEN 3   -> 0x01 0x20 0x18
//   read SR1 / CR1    CMD 0x05 / 0x35, LEN 1
//   write enable      CMD 0x06, LEN 0
//   write SR1, CR1    CMD 0x0002_0001, TXDATA {CR1, SR1}, LEN 0
//
// SPI mode 0: DQ0 changes when SCK falls and the flash samples it when SCK
// rises; the flash's output is sampled one system clock before SCK falls.
// SCK = clk / (2 * (DIV + 1)): 12.5 MHz at the reset value DIV = 1. While the
// FIFO is full the clock stops (SCK low, CS low), so no data is lost however
// slowly firmware reads. Received bytes are packed little-endian: the first
// byte from the flash lands in DATA[7:0].
//
// On an FPGA the SCK output goes to the CCLK pin through STARTUPE2, which
// drops its first few clocks after configuration. The streamer therefore
// sends WakeClocks clocks with CS high after reset, before it reports idle.
//
// Registers, 32-bit accesses:
//   +0x00 CTRL    w   [0] START a command (ignored while busy), [1] ABORT
//                 r   [0] BUSY
//   +0x04 CMD     rw  [7:0] OP, [8] ADDR_EN, [9] QUAD, [15:12] DUMMY clocks,
//                     [18:16] TXLEN bytes (0-4; 5-7 send zeros after the
//                     fourth)
//   +0x08 ADDR    rw  [23:0] flash address
//   +0x0C LEN     rw  [24:0] bytes to read (0 = command only)
//   +0x10 DIV     rw  [7:0] clock divider, reset 1
//   +0x14 TXDATA  rw  bytes sent after the address, [7:0] first
//   +0x18 STATUS  r   [0] BUSY, [1] DONE, [2] UNDERFLOW (DATA read while
//                     empty), [3] ABORTED, [12:8] FIFO level in words.
//                     DONE, UNDERFLOW and ABORTED clear on START.
//   +0x1C DATA    r   next word from the FIFO (0 if empty)
//   +0x20 REMAIN  r   bytes still to be read from the flash
// CMD, ADDR, LEN, DIV and TXDATA ignore writes while busy. START empties the
// FIFO. Other offsets read as 0 and ignore writes.
module qspi_stream #(
  parameter int unsigned FifoDepth  = 16,
  parameter int unsigned WakeClocks = 8,
  parameter int unsigned AddrWidth  = 32,
  parameter int unsigned DataWidth  = 32,
  parameter int unsigned RegAddr    = 12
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

  output logic       sck_o,
  output logic       cs_no,
  output logic [3:0] dq_o,
  output logic [3:0] dq_oe_o,
  input  logic [3:0] dq_i
);

  localparam int unsigned PtrW = $clog2(FifoDepth);
  localparam int unsigned LvlW = $clog2(FifoDepth + 1);

  localparam logic [RegAddr-1:0] CtrlReg   = RegAddr'('h00);
  localparam logic [RegAddr-1:0] CmdReg    = RegAddr'('h04);
  localparam logic [RegAddr-1:0] AddrReg   = RegAddr'('h08);
  localparam logic [RegAddr-1:0] LenReg    = RegAddr'('h0C);
  localparam logic [RegAddr-1:0] DivReg    = RegAddr'('h10);
  localparam logic [RegAddr-1:0] TxReg     = RegAddr'('h14);
  localparam logic [RegAddr-1:0] StatusReg = RegAddr'('h18);
  localparam logic [RegAddr-1:0] DataReg   = RegAddr'('h1C);
  localparam logic [RegAddr-1:0] RemainReg = RegAddr'('h20);

  typedef enum logic [2:0] {
    SWake, SIdle, SCmd, SAddr, STx, SDummy, SData, SGap
  } state_e;

  logic [RegAddr-1:0] reg_addr;
  logic               wr, rd;
  assign reg_addr = device_addr_i[RegAddr-1:0];
  assign wr       = device_req_i &&  device_we_i;
  assign rd       = device_req_i && !device_we_i;

  // Configuration.
  logic [18:0] cmd_q;
  logic [23:0] addr_q;
  logic [24:0] len_q;
  logic [7:0]  div_q;
  logic [31:0] tx_q;

  logic [7:0] op;
  logic       addr_en, quad;
  logic [3:0] dummy;
  logic [2:0] txlen;
  assign op      = cmd_q[7:0];
  assign addr_en = cmd_q[8];
  assign quad    = cmd_q[9];
  assign dummy   = cmd_q[15:12];
  assign txlen   = cmd_q[18:16];

  // Engine.
  state_e      state_q;
  logic        sck_q, cs_nq;
  logic [7:0]  div_cnt_q;
  logic [5:0]  clk_cnt_q;   // SCK clocks left in this phase
  logic [31:0] sh_q;        // bits going out, MSB first on DQ0
  logic [6:0]  byte_q;      // bits of this byte so far
  logic [2:0]  bit_cnt_q;   // clocks left in this byte, minus one
  logic [31:0] word_q;
  logic [1:0]  lane_q;
  logic [24:0] remain_q;
  logic [3:0]  dq_q;        // input register (IOB)
  logic        done_q, underflow_q, aborted_q;

  // FIFO, in distributed RAM.
  (* ram_style = "distributed" *) logic [31:0] fifo_mem [FifoDepth];
  logic [PtrW-1:0] wr_ptr_q, rd_ptr_q;
  logic [LvlW-1:0] level_q;
  logic            fifo_full, fifo_empty;
  assign fifo_full  = level_q == LvlW'(FifoDepth);
  assign fifo_empty = level_q == '0;

  logic busy, start, abort, pop;
  assign busy  = state_q != SIdle;
  assign start = wr && reg_addr == CtrlReg && device_wdata_i[0] && state_q == SIdle;
  assign abort = wr && reg_addr == CtrlReg && device_wdata_i[1] &&
                 state_q != SIdle && state_q != SWake && state_q != SGap;
  assign pop   = rd && reg_addr == DataReg && !fifo_empty;

  // The clock runs in every state but idle and stops low while the FIFO is
  // full in the data phase.
  logic running, stall, tick, rise, fall;
  assign running = state_q != SIdle;
  assign stall   = state_q == SData && !sck_q && fifo_full;
  assign tick    = running && !stall && div_cnt_q == div_q;
  assign rise    = tick && !sck_q && state_q != SGap;
  assign fall    = tick &&  sck_q;

  // Byte and word assembly in the data phase.
  logic [7:0]  byte_next;
  logic        byte_done, last_byte, push;
  logic [31:0] word_next;
  assign byte_next = quad ? {byte_q[3:0], dq_q} : {byte_q[6:0], dq_q[1]};
  assign byte_done = state_q == SData && fall && bit_cnt_q == '0;
  assign last_byte = remain_q == 25'd1;
  always_comb begin
    word_next = word_q;
    word_next[lane_q*8 +: 8] = byte_next;
  end
  assign push = byte_done && (lane_q == 2'd3 || last_byte);

  // The phase after the one that ends: address, TX bytes, dummy, data, gap.
  function automatic state_e next_after(input state_e s);
    state_e n;
    n = SGap;
    unique case (s)
      SCmd:    n = addr_en ? SAddr : (txlen != '0) ? STx : (dummy != '0) ? SDummy :
                   (len_q != '0) ? SData : SGap;
      SAddr:   n = (txlen != '0) ? STx : (dummy != '0) ? SDummy : (len_q != '0) ? SData : SGap;
      STx:     n = (dummy != '0) ? SDummy : (len_q != '0) ? SData : SGap;
      SDummy:  n = (len_q != '0) ? SData : SGap;
      default: n = SGap;
    endcase
    return n;
  endfunction

  function automatic logic [31:0] tx_bytes(input logic [31:0] t);
    return {t[7:0], t[15:8], t[23:16], t[31:24]};
  endfunction

  // Clock count of the phase n, and what it shifts out.
  function automatic logic [5:0] phase_clocks(input state_e n);
    logic [5:0] c;
    unique case (n)
      SAddr:   c = 6'd24;
      STx:     c = {txlen, 3'b000};
      SDummy:  c = {2'b00, dummy};
      SGap:    c = 6'd2;
      default: c = 6'd0;
    endcase
    return c;
  endfunction

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      cmd_q       <= 19'h0810B;
      addr_q      <= '0;
      len_q       <= '0;
      div_q       <= 8'd1;
      tx_q        <= '0;
      state_q     <= SWake;
      sck_q       <= 1'b0;
      cs_nq       <= 1'b1;
      div_cnt_q   <= '0;
      clk_cnt_q   <= 6'(WakeClocks);
      sh_q        <= '0;
      byte_q      <= '0;
      bit_cnt_q   <= '0;
      word_q      <= '0;
      lane_q      <= '0;
      remain_q    <= '0;
      dq_q        <= '0;
      done_q      <= 1'b0;
      underflow_q <= 1'b0;
      aborted_q   <= 1'b0;
      wr_ptr_q    <= '0;
      rd_ptr_q    <= '0;
      level_q     <= '0;
    end else begin
      dq_q <= dq_i;

      if (wr && !busy) begin
        unique case (reg_addr)
          CmdReg:  cmd_q  <= device_wdata_i[18:0];
          AddrReg: addr_q <= device_wdata_i[23:0];
          LenReg:  len_q  <= device_wdata_i[24:0];
          DivReg:  div_q  <= device_wdata_i[7:0];
          TxReg:   tx_q   <= device_wdata_i;
          default: ;
        endcase
      end

      // Divider.
      if (!running || stall || tick) div_cnt_q <= '0;
      else                           div_cnt_q <= div_cnt_q + 8'd1;

      // FIFO pointers.
      if (pop) rd_ptr_q <= rd_ptr_q + 1'b1;
      if (push) begin
        fifo_mem[wr_ptr_q] <= word_next;
        wr_ptr_q           <= wr_ptr_q + 1'b1;
      end
      level_q <= level_q + LvlW'(push) - LvlW'(pop);
      if (rd && reg_addr == DataReg && fifo_empty) underflow_q <= 1'b1;

      if (rise) sck_q <= 1'b1;

      unique case (state_q)
        SWake: begin
          if (fall) begin
            sck_q     <= 1'b0;
            clk_cnt_q <= clk_cnt_q - 6'd1;
            if (clk_cnt_q == 6'd1) state_q <= SIdle;
          end
        end

        SIdle: begin
          if (start) begin
            state_q     <= SCmd;
            cs_nq       <= 1'b0;
            sh_q        <= {op, 24'b0};
            clk_cnt_q   <= 6'd8;
            remain_q    <= len_q;
            lane_q      <= '0;
            word_q      <= '0;
            bit_cnt_q   <= quad ? 3'd1 : 3'd7;
            done_q      <= 1'b0;
            underflow_q <= 1'b0;
            aborted_q   <= 1'b0;
            wr_ptr_q    <= '0;
            rd_ptr_q    <= '0;
            level_q     <= '0;
          end
        end

        SCmd, SAddr, STx, SDummy: begin
          if (fall) begin
            sck_q     <= 1'b0;
            sh_q      <= {sh_q[30:0], 1'b0};
            clk_cnt_q <= clk_cnt_q - 6'd1;
            if (clk_cnt_q == 6'd1) begin
              state_q   <= next_after(state_q);
              clk_cnt_q <= phase_clocks(next_after(state_q));
              if (next_after(state_q) == SAddr) sh_q <= {addr_q, 8'b0};
              if (next_after(state_q) == STx)   sh_q <= tx_bytes(tx_q);
              if (next_after(state_q) == SGap) begin
                cs_nq  <= 1'b1;
                done_q <= 1'b1;
              end
            end
          end
        end

        SData: begin
          if (fall) begin
            sck_q <= 1'b0;
            if (bit_cnt_q == '0) begin
              bit_cnt_q <= quad ? 3'd1 : 3'd7;
              byte_q    <= '0;
              remain_q  <= remain_q - 25'd1;
              lane_q    <= lane_q + 2'd1;
              word_q    <= push ? '0 : word_next;
              if (last_byte) begin
                state_q   <= SGap;
                clk_cnt_q <= phase_clocks(SGap);
                cs_nq     <= 1'b1;
                done_q    <= 1'b1;
              end
            end else begin
              bit_cnt_q <= bit_cnt_q - 3'd1;
              byte_q    <= byte_next[6:0];
            end
          end
        end

        // CS high for two SCK periods before the next command, with SCK low.
        SGap: begin
          if (tick) begin
            clk_cnt_q <= clk_cnt_q - 6'd1;
            if (clk_cnt_q == 6'd1) state_q <= SIdle;
          end
        end

        default: state_q <= SIdle;
      endcase

      if (abort) begin
        state_q   <= SGap;
        clk_cnt_q <= phase_clocks(SGap);
        sck_q     <= 1'b0;
        cs_nq     <= 1'b1;
        aborted_q <= 1'b1;
        wr_ptr_q  <= '0;
        rd_ptr_q  <= '0;
        level_q   <= '0;
      end
    end
  end

  // Pins. DQ2 (WP#) and DQ3 (HOLD#) are held high except while a quad read
  // gives all four lines to the flash. A quad read also releases DQ0 from its
  // dummy clocks onwards, and keeps the lines released through the gap so
  // the flash can stop driving after CS rises.
  logic released;
  assign released = quad && len_q != '0 &&
                    (state_q == SDummy || state_q == SData || state_q == SGap);
  assign sck_o   = sck_q;
  assign cs_no   = cs_nq;
  assign dq_o    = {2'b11, 1'b0, sh_q[31]};
  assign dq_oe_o = released ? 4'b0000 : 4'b1101;

  // Bus reads.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      device_rvalid_o <= 1'b0;
      device_rdata_o  <= '0;
    end else begin
      device_rvalid_o <= device_req_i;
      device_rdata_o  <= '0;
      if (rd) begin
        unique case (reg_addr)
          CtrlReg:   device_rdata_o <= {31'b0, busy};
          CmdReg:    device_rdata_o <= {13'b0, cmd_q};
          AddrReg:   device_rdata_o <= {8'b0, addr_q};
          LenReg:    device_rdata_o <= {7'b0, len_q};
          DivReg:    device_rdata_o <= {24'b0, div_q};
          TxReg:     device_rdata_o <= tx_q;
          StatusReg: device_rdata_o <= {19'b0, 5'(level_q), 4'b0, aborted_q, underflow_q,
                                        done_q, busy};
          DataReg:   device_rdata_o <= fifo_empty ? '0 : fifo_mem[rd_ptr_q];
          RemainReg: device_rdata_o <= {7'b0, remain_q};
          default:   device_rdata_o <= '0;
        endcase
      end
    end
  end

  logic [AddrWidth-1-RegAddr:0] unused_device_addr;
  logic [3:0]                   unused_be;
  logic [1:0]                   unused_cmd;
  assign unused_device_addr = device_addr_i[AddrWidth-1:RegAddr];
  assign unused_be          = device_be_i;
  assign unused_cmd         = cmd_q[11:10];

endmodule

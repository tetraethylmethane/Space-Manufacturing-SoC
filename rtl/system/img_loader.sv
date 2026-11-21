// Program reload from flash after a fault, at soc_pkg::RELOAD_BASE.
//
// A reset alone does not repair a program whose RAM image was corrupted
// before the fault was caught, because the RAM keeps its contents through a
// reset. When the system watchdog resets the SoC (reset_i), this block keeps
// the core in reset, reads a program image from the configuration flash
// through the QSPI streamer, writes it into RAM, checks its CRC, and only
// then lets the core run. A power-on reset does not reload: the bitstream's
// RAM image is used as it is.
//
// Image in flash, at FLASH_ADDR (little-endian words):
//   word 0   magic 0x494D4731 ("1GMI" in memory, written by
//            util/make_flash_image.py)
//   word 1   length in words, at most the RAM size
//   word 2   CRC-32 (as zlib.crc32) of the payload bytes
//   word 3.. payload, loaded at the RAM base
// If the magic or length is wrong the RAM is left alone and the core starts
// as after any reset. If the CRC is wrong the core starts anyway (the RAM has
// been overwritten) and STATUS says so.
//
// Registers (on the power-on reset, so they survive the reset they follow):
//   +0x00 CTRL       rw  [0] ENABLE (reset 1), [1] LOCK: once set, CTRL and
//                        FLASH_ADDR ignore writes until power-on
//   +0x04 FLASH_ADDR rw  image offset in flash; reset 0x0038_0000
//   +0x08 STATUS     r   [2:0] last attempt: 0 none, 1 loaded, 2 no image,
//                        3 too large, 4 CRC mismatch; [8] busy
//   +0x0C LOADS      r   images loaded with a good CRC
//   +0x10 WORDS      r   words written by the last attempt
//   +0x14 CRC        r   CRC computed by the last attempt
// Other offsets read 0.
module img_loader #(
  parameter int unsigned MemWords     = 32768,
  parameter logic [23:0] DefaultFlash = 24'h38_0000,
  parameter logic [31:0] Magic        = 32'h494D_4731,
  parameter int unsigned RegAddr      = 12
) (
  input  logic clk_i,
  input  logic rst_ni,      // power-on reset
  input  logic soc_rst_ni,  // the SoC reset; loading starts once it is released

  input  logic reset_i,     // the system watchdog starts a reset
  output logic busy_o,      // hold the core in reset, and take the bus
  output logic loaded_o,    // pulses when an image is loaded with a good CRC

  // Master on the QSPI streamer's register port.
  output logic        q_req_o,
  output logic        q_we_o,
  output logic [31:0] q_addr_o,
  output logic [31:0] q_wdata_o,
  input  logic        q_rvalid_i,
  input  logic [31:0] q_rdata_i,

  // RAM writes (whole words).
  output logic        m_req_o,
  output logic [31:0] m_addr_o,
  output logic [31:0] m_wdata_o,

  input  logic        reg_req_i,
  input  logic [31:0] reg_addr_i,
  input  logic        reg_we_i,
  input  logic [3:0]  reg_be_i,
  input  logic [31:0] reg_wdata_i,
  output logic        reg_rvalid_o,
  output logic [31:0] reg_rdata_o
);

  localparam logic [RegAddr-1:0] CtrlReg   = RegAddr'('h00);
  localparam logic [RegAddr-1:0] FlashReg  = RegAddr'('h04);
  localparam logic [RegAddr-1:0] StatusReg = RegAddr'('h08);
  localparam logic [RegAddr-1:0] LoadsReg  = RegAddr'('h0C);
  localparam logic [RegAddr-1:0] WordsReg  = RegAddr'('h10);
  localparam logic [RegAddr-1:0] CrcReg    = RegAddr'('h14);

  // QSPI streamer registers (rtl/system/qspi_stream.sv).
  localparam logic [31:0] QCtrl = 32'h00, QCmd = 32'h04, QAddr = 32'h08, QLen = 32'h0C,
                          QDiv = 32'h10, QStatus = 32'h18, QData = 32'h1C;
  localparam logic [31:0] FastRead = 32'h0000_810B;  // 0x0B, address, 8 dummy clocks

  localparam logic [2:0] StNone = 3'd0, StLoaded = 3'd1, StNoImage = 3'd2, StTooLarge = 3'd3,
                         StBadCrc = 3'd4;

  typedef enum logic [3:0] {
    SIdle, SWaitRst, SWaitQ, SSetup, SStart, SPoll, SPop, SCheck, SDone
  } state_e;

  function automatic logic [31:0] crc_word(logic [31:0] crc, logic [31:0] w);
    for (int i = 0; i < 32; i++) begin
      crc = (crc >> 1) ^ (32'hEDB8_8320 & {32{crc[0] ^ w[i]}});
    end
    return crc;
  endfunction

  state_e      state_q;
  logic        enable_q, lock_q, pending_q, header_q;
  logic [23:0] flash_q;
  logic [2:0]  status_q, setup_q;
  logic [31:0] loads_q, words_q, crc_q, len_q, want_crc_q, count_q;
  logic [1:0]  hdr_idx_q;
  logic        q_wait_q;

  // One register access to the QSPI streamer at a time.
  logic        q_req;
  logic        q_we;
  logic [31:0] q_addr, q_wdata;

  always_comb begin
    q_req   = 1'b0;
    q_we    = 1'b0;
    q_addr  = QStatus;
    q_wdata = '0;
    if (!q_wait_q) begin
      case (state_q)
        SWaitQ, SPoll: q_req = 1'b1;                 // read STATUS
        SSetup: begin
          q_req = 1'b1;
          q_we  = 1'b1;
          case (setup_q)
            3'd0: begin q_addr = QCmd;  q_wdata = FastRead; end
            3'd1: begin q_addr = QDiv;  q_wdata = 32'd0; end  // SCK = clock / 2
            3'd2: begin q_addr = QAddr; q_wdata = 32'(flash_q) + (header_q ? 32'd0 : 32'd12); end
            default: begin q_addr = QLen; q_wdata = header_q ? 32'd12 : {len_q[29:0], 2'b00}; end
          endcase
        end
        SStart: begin q_req = 1'b1; q_we = 1'b1; q_addr = QCtrl; q_wdata = 32'd1; end
        SPop:   begin q_req = 1'b1; q_addr = QData; end
        default: ;
      endcase
    end
  end

  assign q_req_o   = q_req;
  assign q_we_o    = q_we;
  assign q_addr_o  = q_addr;
  assign q_wdata_o = q_wdata;

  // A payload word goes to RAM the clock its DATA read returns.
  logic got_word;
  assign got_word  = q_wait_q && state_q == SPop && q_rvalid_i && !header_q;
  assign m_req_o   = got_word;
  assign m_addr_o  = {count_q[29:0], 2'b00};
  assign m_wdata_o = q_rdata_i;

  assign busy_o   = state_q != SIdle || pending_q;
  assign loaded_o = state_q == SCheck && !header_q && ~crc_q == want_crc_q;

  logic reg_wr;
  logic [RegAddr-1:0] reg_a;
  assign reg_a  = reg_addr_i[RegAddr-1:0];
  assign reg_wr = reg_req_i && reg_we_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q    <= SIdle;
      enable_q   <= 1'b1;
      lock_q     <= 1'b0;
      pending_q  <= 1'b0;
      flash_q    <= DefaultFlash;
      status_q   <= StNone;
      loads_q    <= '0;
      words_q    <= '0;
      crc_q      <= '0;
      len_q      <= '0;
      want_crc_q <= '0;
      count_q    <= '0;
      hdr_idx_q  <= '0;
      header_q   <= 1'b1;
      setup_q    <= '0;
      q_wait_q   <= 1'b0;
    end else begin
      if (reset_i && enable_q) pending_q <= 1'b1;

      // Bus handshake: a request is answered the next clock.
      if (q_req) q_wait_q <= 1'b1;
      if (q_wait_q && q_rvalid_i) q_wait_q <= 1'b0;

      case (state_q)
        SIdle: if (pending_q && !reset_i) begin
          state_q <= SWaitRst;
        end
        // The QSPI streamer comes out of the SoC reset, then sends its wake
        // clocks; wait for it to go idle.
        SWaitRst: if (soc_rst_ni) begin
          pending_q <= 1'b0;
          header_q  <= 1'b1;
          hdr_idx_q <= '0;
          count_q   <= '0;
          crc_q     <= '1;
          state_q   <= SWaitQ;
        end
        SWaitQ: if (q_wait_q && q_rvalid_i && !q_rdata_i[0]) begin
          setup_q <= '0;
          state_q <= SSetup;
        end
        SSetup: if (q_wait_q && q_rvalid_i) begin
          setup_q <= setup_q + 3'd1;
          if (setup_q == 3'd3) state_q <= SStart;
        end
        SStart: if (q_wait_q && q_rvalid_i) state_q <= SPoll;
        // Words waiting in the FIFO: STATUS bits 12:8.
        SPoll: if (q_wait_q && q_rvalid_i) begin
          if (q_rdata_i[12:8] != 5'd0) state_q <= SPop;
        end
        SPop: if (q_wait_q && q_rvalid_i) begin
          state_q <= SPoll;
          if (header_q) begin
            hdr_idx_q <= hdr_idx_q + 2'd1;
            case (hdr_idx_q)
              2'd0: if (q_rdata_i != Magic) begin status_q <= StNoImage; state_q <= SDone; end
              2'd1: begin
                len_q <= q_rdata_i;
                if (q_rdata_i == '0 || q_rdata_i > 32'(MemWords)) begin
                  status_q <= StTooLarge;
                  state_q  <= SDone;
                end
              end
              default: begin
                want_crc_q <= q_rdata_i;
                header_q   <= 1'b0;
                setup_q    <= 3'd2;   // new ADDR and LEN, then START
                state_q    <= SSetup;
              end
            endcase
          end else begin
            crc_q   <= crc_word(crc_q, q_rdata_i);
            count_q <= count_q + 32'd1;
            if (count_q + 32'd1 == len_q) state_q <= SCheck;
          end
        end
        SCheck: begin
          words_q  <= count_q;
          status_q <= (~crc_q == want_crc_q) ? StLoaded : StBadCrc;
          if (~crc_q == want_crc_q && loads_q != '1) loads_q <= loads_q + 32'd1;
          crc_q    <= ~crc_q;
          state_q  <= SDone;
        end
        SDone: if (!q_wait_q) begin
          if (status_q == StNoImage || status_q == StTooLarge) words_q <= '0;
          state_q <= SIdle;
        end
        default: state_q <= SIdle;
      endcase

      if (reg_wr && !lock_q) begin
        if (reg_a == CtrlReg) begin
          enable_q <= reg_wdata_i[0];
          lock_q   <= reg_wdata_i[1];
        end
        if (reg_a == FlashReg) flash_q <= reg_wdata_i[23:0];
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      reg_rvalid_o <= 1'b0;
      reg_rdata_o  <= '0;
    end else begin
      reg_rvalid_o <= reg_req_i;
      reg_rdata_o  <= '0;
      if (reg_req_i && !reg_we_i) begin
        case (reg_a)
          CtrlReg:   reg_rdata_o <= {30'b0, lock_q, enable_q};
          FlashReg:  reg_rdata_o <= {8'b0, flash_q};
          StatusReg: reg_rdata_o <= {23'b0, busy_o, 5'b0, status_q};
          LoadsReg:  reg_rdata_o <= loads_q;
          WordsReg:  reg_rdata_o <= words_q;
          CrcReg:    reg_rdata_o <= crc_q;
          default:   reg_rdata_o <= '0;
        endcase
      end
    end
  end

  logic unused;
  assign unused = ^{reg_addr_i[31:RegAddr], reg_be_i, reg_wdata_i[31:24]};

endmodule

// OV7670 camera capture at soc_pkg::CAMERA_BASE, with the frame buffer at
// soc_pkg::FBUF_BASE.
//
// Captures one greyscale frame on request: the camera sends YUV422, and only
// the Y bytes are kept, one byte per pixel, row after row from FBUF_BASE.
// The camera is configured over SCCB on the shared I2C bus (address 0x21);
// this block only drives XCLK and takes the pixels.
//
// The camera's PCLK, HREF, VSYNC and D[7:0] are sampled with the system
// clock, not used as a clock: each goes through the same three registers,
// and a byte is taken from the sample just before PCLK is seen rising, so it
// lies within a system clock either side of the camera's rising edge. The
// camera changes its outputs on the falling edge, which leaves at least one
// system clock of margin for PCLK up to a quarter of the system clock. XCLK
// is the system clock divided by XclkDiv (12.5 MHz from 50 MHz); with the
// camera's CLKRC divider at 2, PCLK is 6.25 MHz.
//
// A capture waits for the start of a frame (VSYNC rising, then falling),
// stores WIDTH pixels of each of HEIGHT lines, and finishes after the last
// line. WIDTH must be a multiple of 4.
//
// Registers, 32-bit accesses:
//   +0x00 CTRL     w  [0] CAPTURE the next frame (ignored while busy),
//                     [1] ABORT
//                  r  [0] BUSY
//   +0x04 STATUS   r  [0] BUSY, [1] DONE, [2] TIMEOUT (no complete frame within
//                     TIMEOUT clocks), [3] SHORT_FRAME (VSYNC came before HEIGHT
//                     lines), [4] LINE_ERR (a line did not have WIDTH pixels),
//                     [5] OVERFLOW (WIDTH x HEIGHT exceeds the buffer; the rest
//                     was dropped), [6] ABORTED. Bits 1-6 clear on CAPTURE.
//   +0x08 WIDTH    rw pixels per line, reset 320
//   +0x0C HEIGHT   rw lines per frame, reset 240
//   +0x10 FORMAT   rw [0] Y_ODD: Y is the second byte of each pair (UYVY);
//                     reset 0 (YUYV, the OV7670 default)
//   +0x14 TIMEOUT  rw clocks from CAPTURE to the end of the frame, reset
//                     100,000,000 (2 s)
//   +0x18 LINES    r  lines stored in the current or last capture
//   +0x1C FRAMES   r  frames captured since reset
//   +0x20 XCLK     rw [0] XCLK on, reset 1 (SCCB needs XCLK running)
//   +0x24 LINE_LEN r  pixels in the last line received
// WIDTH, HEIGHT, FORMAT and TIMEOUT ignore writes while busy. Other offsets
// read as 0 and ignore writes.
//
// Frame buffer: FbBytes bytes, read-only from the bus as 32-bit words (pixel
// n in byte n % 4 of word n / 4). Writes, and reads beyond FbBytes, return
// err.
module cam_capture #(
  parameter int unsigned FbBytes        = 76800,  // 320 x 240
  parameter int unsigned XclkDiv        = 4,      // even
  parameter logic [31:0] DefaultTimeout = 32'd100_000_000,
  parameter int unsigned AddrWidth      = 32,
  parameter int unsigned DataWidth      = 32,
  parameter int unsigned RegAddr        = 12
) (
  input  logic clk_i,
  input  logic rst_ni,

  // Registers.
  input  logic                 device_req_i,
  input  logic [AddrWidth-1:0] device_addr_i,
  input  logic                 device_we_i,
  input  logic [3:0]           device_be_i,
  input  logic [DataWidth-1:0] device_wdata_i,
  output logic                 device_rvalid_o,
  output logic [DataWidth-1:0] device_rdata_o,

  // Frame buffer.
  input  logic                 fb_req_i,
  input  logic [AddrWidth-1:0] fb_addr_i,
  input  logic                 fb_we_i,
  input  logic [3:0]           fb_be_i,
  input  logic [DataWidth-1:0] fb_wdata_i,
  output logic                 fb_rvalid_o,
  output logic [DataWidth-1:0] fb_rdata_o,
  output logic                 fb_err_o,

  // Camera.
  output logic       xclk_o,
  input  logic       pclk_i,
  input  logic       href_i,
  input  logic       vsync_i,
  input  logic [7:0] d_i
);

  localparam int unsigned FbWords = FbBytes / 4;
  localparam int unsigned FbAw    = $clog2(FbWords);
  localparam int unsigned XDivW   = $clog2(XclkDiv);

  localparam logic [RegAddr-1:0] CtrlReg    = RegAddr'('h00);
  localparam logic [RegAddr-1:0] StatusReg  = RegAddr'('h04);
  localparam logic [RegAddr-1:0] WidthReg   = RegAddr'('h08);
  localparam logic [RegAddr-1:0] HeightReg  = RegAddr'('h0C);
  localparam logic [RegAddr-1:0] FormatReg  = RegAddr'('h10);
  localparam logic [RegAddr-1:0] TimeoutReg = RegAddr'('h14);
  localparam logic [RegAddr-1:0] LinesReg   = RegAddr'('h18);
  localparam logic [RegAddr-1:0] FramesReg  = RegAddr'('h1C);
  localparam logic [RegAddr-1:0] XclkReg    = RegAddr'('h20);
  localparam logic [RegAddr-1:0] LineLenReg = RegAddr'('h24);

  typedef enum logic [1:0] {SIdle, SWaitVs, SInVs, SActive} state_e;

  logic [RegAddr-1:0] reg_addr;
  logic               wr, rd;
  assign reg_addr = device_addr_i[RegAddr-1:0];
  assign wr       = device_req_i &&  device_we_i;
  assign rd       = device_req_i && !device_we_i;

  // XCLK.
  logic [XDivW-1:0] xdiv_q;
  logic             xclk_q, xclk_en_q;
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      xdiv_q <= '0;
      xclk_q <= 1'b0;
    end else if (!xclk_en_q) begin
      xdiv_q <= '0;
      xclk_q <= 1'b0;
    end else if (xdiv_q == XDivW'(XclkDiv / 2 - 1)) begin
      xdiv_q <= '0;
      xclk_q <= ~xclk_q;
    end else begin
      xdiv_q <= xdiv_q + 1'b1;
    end
  end
  assign xclk_o = xclk_q;

  // Camera inputs, three registers each.
  logic [2:0] pclk_s, href_s, vsync_s;
  logic [7:0] d_s [3];
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      pclk_s  <= '0;
      href_s  <= '0;
      vsync_s <= '0;
      d_s     <= '{default: '0};
    end else begin
      pclk_s  <= {pclk_s[1:0], pclk_i};
      href_s  <= {href_s[1:0], href_i};
      vsync_s <= {vsync_s[1:0], vsync_i};
      d_s     <= '{d_i, d_s[0], d_s[1]};
    end
  end

  logic       pclk_rise, vs_rise, vs_fall, href_fall, href_at;
  logic [7:0] d_at;
  assign pclk_rise = pclk_s[1] && !pclk_s[2];
  assign vs_rise   = vsync_s[1] && !vsync_s[2];
  assign vs_fall   = !vsync_s[1] && vsync_s[2];
  assign href_fall = !href_s[1] && href_s[2];
  // The sample before PCLK was seen high.
  assign d_at      = d_s[2];
  assign href_at   = href_s[2];

  // Configuration and state.
  state_e      state_q;
  logic [15:0] width_q, height_q;
  logic        y_odd_q;
  logic [31:0] timeout_q, timer_q;
  logic        done_q, timeout_err_q, short_q, line_err_q, overflow_q, aborted_q;
  logic [15:0] x_q, y_q, line_len_q;
  logic [31:0] line_base_q, frames_q;
  logic        odd_q;          // second byte of a pair
  logic [23:0] word_q;         // first three pixels of a word

  logic busy, capture, abort;
  assign busy    = state_q != SIdle;
  assign capture = wr && reg_addr == CtrlReg && device_wdata_i[0] && !busy;
  assign abort   = wr && reg_addr == CtrlReg && device_wdata_i[1] && busy;

  // Pixel store.
  logic        is_y, in_line, pix;
  logic [31:0] pix_addr;
  assign is_y     = odd_q == y_odd_q;
  assign in_line  = x_q < width_q;
  assign pix      = state_q == SActive && pclk_rise && href_at && is_y;
  assign pix_addr = line_base_q + 32'(x_q);

  logic             fb_we;
  logic [FbAw-1:0]  fb_waddr;
  logic [31:0]      fb_wdata;
  assign fb_we    = pix && in_line && pix_addr[1:0] == 2'd3 && pix_addr < 32'(FbBytes);
  assign fb_waddr = FbAw'(pix_addr[31:2]);
  assign fb_wdata = {d_at, word_q};

  logic last_line;
  assign last_line = y_q + 16'd1 >= height_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q       <= SIdle;
      width_q       <= 16'd320;
      height_q      <= 16'd240;
      y_odd_q       <= 1'b0;
      timeout_q     <= DefaultTimeout;
      timer_q       <= '0;
      xclk_en_q     <= 1'b1;
      done_q        <= 1'b0;
      timeout_err_q <= 1'b0;
      short_q       <= 1'b0;
      line_err_q    <= 1'b0;
      overflow_q    <= 1'b0;
      aborted_q     <= 1'b0;
      x_q           <= '0;
      y_q           <= '0;
      line_len_q    <= '0;
      line_base_q   <= '0;
      frames_q      <= '0;
      odd_q         <= 1'b0;
      word_q        <= '0;
    end else begin
      if (wr && !busy) begin
        unique case (reg_addr)
          WidthReg:   width_q   <= device_wdata_i[15:0];
          HeightReg:  height_q  <= device_wdata_i[15:0];
          FormatReg:  y_odd_q   <= device_wdata_i[0];
          TimeoutReg: timeout_q <= device_wdata_i;
          default: ;
        endcase
      end
      if (wr && reg_addr == XclkReg) xclk_en_q <= device_wdata_i[0];

      if (busy) timer_q <= timer_q + 32'd1;

      unique case (state_q)
        SIdle: begin
          if (capture) begin
            state_q       <= SWaitVs;
            timer_q       <= '0;
            done_q        <= 1'b0;
            timeout_err_q <= 1'b0;
            short_q       <= 1'b0;
            line_err_q    <= 1'b0;
            aborted_q     <= 1'b0;
            y_q           <= '0;
            overflow_q    <= 32'(width_q) * 32'(height_q) > 32'(FbBytes);
          end
        end

        // Start of frame: VSYNC high, then low.
        SWaitVs: if (vs_rise) state_q <= SInVs;
        SInVs: begin
          if (vs_fall) begin
            state_q     <= SActive;
            x_q         <= '0;
            odd_q       <= 1'b0;
            line_base_q <= '0;
          end
        end

        SActive: begin
          if (pclk_rise && href_at) begin
            odd_q <= ~odd_q;
            if (is_y) begin
              if (x_q != 16'hFFFF) x_q <= x_q + 16'd1;
              if (in_line) begin
                unique case (pix_addr[1:0])
                  2'd0:    word_q[7:0]   <= d_at;
                  2'd1:    word_q[15:8]  <= d_at;
                  2'd2:    word_q[23:16] <= d_at;
                  default: ;  // the word is written out
                endcase
              end
            end
          end
          if (href_fall) begin
            line_len_q <= x_q;
            if (x_q != width_q) line_err_q <= 1'b1;
            x_q         <= '0;
            odd_q       <= 1'b0;
            y_q         <= y_q + 16'd1;
            line_base_q <= line_base_q + 32'(width_q);
            if (last_line) begin
              state_q  <= SIdle;
              done_q   <= 1'b1;
              frames_q <= frames_q + 32'd1;
            end
          end
          // A new frame before HEIGHT lines: keep what arrived.
          if (vs_rise) begin
            state_q  <= SIdle;
            done_q   <= 1'b1;
            short_q  <= 1'b1;
            frames_q <= frames_q + 32'd1;
          end
        end

        default: state_q <= SIdle;
      endcase

      if (busy && timer_q >= timeout_q && !(state_q == SActive && (href_fall || vs_rise))) begin
        state_q       <= SIdle;
        timeout_err_q <= 1'b1;
      end
      if (abort) begin
        state_q   <= SIdle;
        aborted_q <= 1'b1;
      end
    end
  end

  // Frame buffer: written by the capture, read by the bus. Built from banks
  // of 1,024 words, one block RAM tile each, so 19,200 words take 19 tiles;
  // as a single array, synthesis rounds the depth up to 32K words (32 tiles).
  localparam int unsigned BankWords = 1024;
  localparam int unsigned Banks     = (FbWords + BankWords - 1) / BankWords;
  localparam int unsigned BankSelW  = FbAw - 10;

  logic [FbAw-1:0]     fb_raddr;
  logic [BankSelW-1:0] rbank_q;
  logic [31:0]         bank_rdata [Banks];
  assign fb_raddr = FbAw'(fb_addr_i[FbAw+1:2]);

  for (genvar b = 0; b < Banks; b++) begin : g_bank
    logic [31:0] mem [BankWords];
    always_ff @(posedge clk_i) begin
      if (fb_we && fb_waddr[FbAw-1:10] == BankSelW'(b)) mem[fb_waddr[9:0]] <= fb_wdata;
    end
    always_ff @(posedge clk_i) begin
      if (fb_req_i) bank_rdata[b] <= mem[fb_raddr[9:0]];
    end
  end

  always_ff @(posedge clk_i) begin
    if (fb_req_i) rbank_q <= fb_raddr[FbAw-1:10];
  end

  logic [31:0] fb_rdata_q;
  always_comb begin
    fb_rdata_q = '0;
    for (int b = 0; b < Banks; b++) if (rbank_q == BankSelW'(b)) fb_rdata_q = bank_rdata[b];
  end

  logic fb_bad;
  assign fb_bad = fb_we_i || (fb_addr_i[16:0] >= 17'(FbBytes));
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      fb_rvalid_o <= 1'b0;
      fb_err_o    <= 1'b0;
    end else begin
      fb_rvalid_o <= fb_req_i;
      fb_err_o    <= fb_req_i && fb_bad;
    end
  end
  assign fb_rdata_o = fb_rdata_q;

  // Register reads.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      device_rvalid_o <= 1'b0;
      device_rdata_o  <= '0;
    end else begin
      device_rvalid_o <= device_req_i;
      device_rdata_o  <= '0;
      if (rd) begin
        unique case (reg_addr)
          CtrlReg:    device_rdata_o <= {31'b0, busy};
          StatusReg:  device_rdata_o <= {25'b0, aborted_q, overflow_q, line_err_q, short_q,
                                         timeout_err_q, done_q, busy};
          WidthReg:   device_rdata_o <= {16'b0, width_q};
          HeightReg:  device_rdata_o <= {16'b0, height_q};
          FormatReg:  device_rdata_o <= {31'b0, y_odd_q};
          TimeoutReg: device_rdata_o <= timeout_q;
          LinesReg:   device_rdata_o <= {16'b0, y_q};
          FramesReg:  device_rdata_o <= frames_q;
          XclkReg:    device_rdata_o <= {31'b0, xclk_en_q};
          LineLenReg: device_rdata_o <= {16'b0, line_len_q};
          default:    device_rdata_o <= '0;
        endcase
      end
    end
  end

  logic unused;
  assign unused = ^{device_addr_i[AddrWidth-1:RegAddr], device_be_i, fb_addr_i[AddrWidth-1:17],
                    fb_addr_i[1:0], fb_be_i, fb_wdata_i, pclk_s[0], href_s[0], vsync_s[0]};

endmodule

// Behavioural model of the S25FL128S SPI flash, enough for the QSPI streamer:
// read (0x03), fast read (0x0B), quad output read (0x6B, 8 dummy clocks, only
// while CR1 QUAD is set), read ID (0x9F), read SR1 (0x05) and CR1 (0x35),
// write enable / disable (0x06 / 0x04) and write registers (0x01: SR1 then
// CR1, applied when CS rises, only after a write enable).
//
// The contents are a fixed function of the address, byte_at(), so a test can
// check any range without loading a memory. SPI mode 0: the model samples DQ0
// when SCK rises and changes its outputs when SCK falls.
module qspi_flash_model #(
  parameter bit QuadInit = 1'b0,
  // An image can be laid over the contents at ImageBase: a test writes
  // image[] and image_len, or passes +flash_image=<hex file, one byte per
  // line> and +flash_image_len=<bytes>.
  parameter logic [23:0] ImageBase = 24'h38_0000,
  parameter int unsigned ImageMax  = 32'h2_0010
) (
  input  logic       rst_ni,
  input  logic       sck_i,
  input  logic       cs_ni,
  input  logic [3:0] dq_i,
  output logic [3:0] dq_o,
  output logic [3:0] dq_oe_o
);

  logic [7:0] image [ImageMax];
  int unsigned image_len = 0;
  initial begin
    string f;
    if ($value$plusargs("flash_image=%s", f)) begin
      $readmemh(f, image);
      void'($value$plusargs("flash_image_len=%d", image_len));
    end
  end

  localparam int unsigned IdxW = $clog2(ImageMax);
  function automatic logic [7:0] byte_at(input logic [23:0] a);
    int unsigned off;
    off = 32'(a) - 32'(ImageBase);
    if (a >= ImageBase && off < image_len) return image[IdxW'(off)];
    return (a[7:0] * 8'h1D) ^ a[15:8] ^ {a[19:16], a[23:20]} ^ 8'hA5;
  endfunction

  logic [7:0]  sr1, cr1, wr_sr1, wr_cr1;
  logic        wel;
  int          n;          // rising SCK edges since CS fell
  logic [7:0]  op;
  logic [23:0] addr;
  logic [2:0]  wr_count;

  // Data starts after this many clocks; -1 = command sends nothing.
  function automatic int data_start(input logic [7:0] o);
    case (o)
      8'h03:               return 32;
      8'h0B, 8'h6B:        return 40;
      8'h9F, 8'h05, 8'h35: return 8;
      default:             return -1;
    endcase
  endfunction

  function automatic logic [7:0] out_byte(input int i);
    case (op)
      8'h9F:   return (i == 0) ? 8'h01 : (i == 1) ? 8'h20 : (i == 2) ? 8'h18 : 8'hFF;
      8'h05:   return sr1;
      8'h35:   return cr1;
      default: return byte_at(addr + 24'(i));
    endcase
  endfunction

  // Only DQ0 carries input: there are no quad-input commands.
  logic unused_dq;
  assign unused_dq = ^dq_i[3:1];

  logic quad_out;
  assign quad_out = op == 8'h6B;

  // Inputs on the rising edge.
  always @(posedge sck_i or posedge cs_ni or negedge rst_ni) begin
    if (!rst_ni) begin
      sr1      <= 8'h00;
      cr1      <= QuadInit ? 8'h02 : 8'h00;
      wel      <= 1'b0;
      n        <= 0;
      op       <= '0;
      addr     <= '0;
      wr_count <= '0;
    end else if (cs_ni) begin
      // End of a command.
      if (op == 8'h01 && wel && wr_count != 0) begin
        sr1 <= wr_sr1;
        if (wr_count >= 2) cr1 <= wr_cr1;
        wel <= 1'b0;
      end
      if (op == 8'h06 && n == 8) wel <= 1'b1;
      if (op == 8'h04 && n == 8) wel <= 1'b0;
      n        <= 0;
      op       <= '0;
      wr_count <= '0;
    end else begin
      n <= n + 1;
      if (n < 8) op <= {op[6:0], dq_i[0]};
      if (n >= 8 && n < 32 && data_start(op) >= 32) addr <= {addr[22:0], dq_i[0]};
      if (op == 8'h01 && n >= 8 && n < 24) begin
        if (n < 16) wr_sr1 <= {wr_sr1[6:0], dq_i[0]};
        else        wr_cr1 <= {wr_cr1[6:0], dq_i[0]};
        if (n == 15 || n == 23) wr_count <= wr_count + 3'd1;
      end
    end
  end

  // Outputs on the falling edge, from the clock after the last input bit.
  always @(negedge sck_i or posedge cs_ni or negedge rst_ni) begin
    if (!rst_ni || cs_ni) begin
      dq_o    <= '0;
      dq_oe_o <= '0;
    end else if (data_start(op) >= 0 && n >= data_start(op) &&
                 !(quad_out && !cr1[1])) begin
      int k;
      logic [7:0] b;
      k = n - data_start(op);
      if (quad_out) begin
        b       = out_byte(k / 2);
        dq_o    <= (k % 2 == 0) ? b[7:4] : b[3:0];
        dq_oe_o <= 4'b1111;
      end else begin
        b       = out_byte(k / 8);
        dq_o    <= {2'b00, b[7 - (k % 8)], 1'b0};
        dq_oe_o <= 4'b0010;
      end
    end
  end

endmodule

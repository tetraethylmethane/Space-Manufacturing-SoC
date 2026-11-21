// Behavioural model of the OV7670's parallel output in YUV422.
//
// PCLK toggles every PclkDiv rising edges of xclk_i (PclkDiv = 1 is the
// camera's CLKRC divide-by-2). VSYNC, HREF and D change when PCLK falls.
// A frame is VsyncLines line periods with VSYNC high, VBack idle lines,
// height_i active lines with HREF high for 2 x width bytes each, then VFront
// idle lines. Line short_line_i is four pixels short, to test error handling.
//
// Pixel (x, y) of frame f has Y = x + 3y + 17f (mod 256); the chroma byte that
// follows (or precedes, with yodd_i) is ~Y, so taking the wrong byte shows.
module ov7670_model #(
  parameter int PclkDiv    = 1,
  parameter int HBlank     = 16,
  parameter int VsyncLines = 3,
  parameter int VBack      = 2,
  parameter int VFront     = 2
) (
  input  logic        rst_ni,
  input  logic        xclk_i,
  input  logic [15:0] width_i,
  input  logic [15:0] height_i,
  input  logic [15:0] short_line_i,
  input  logic        yodd_i,
  output logic        pclk_o,
  output logic        href_o,
  output logic        vsync_o,
  output logic [7:0]  d_o,
  output int          frame_o
);

  int div, col, line;

  always @(posedge xclk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      div     <= 0;
      col     <= 0;
      line    <= 0;
      frame_o <= 0;
      pclk_o  <= 1'b0;
      href_o  <= 1'b0;
      vsync_o <= 1'b0;
      d_o     <= '0;
    end else if (div != PclkDiv - 1) begin
      div <= div + 1;
    end else begin
      div    <= 0;
      pclk_o <= ~pclk_o;
      if (pclk_o) begin
        // PCLK falls: move on one byte and drive it.
        int c, l, f, ly, w, px;
        logic [7:0] y;
        c = col + 1;
        l = line;
        f = frame_o;
        // >= so that a size change mid-frame still ends the line and frame.
        if (c >= 2 * int'(width_i) + HBlank) begin
          c = 0;
          l = l + 1;
          if (l >= VsyncLines + VBack + int'(height_i) + VFront) begin
            l = 0;
            f = f + 1;
          end
        end
        col     <= c;
        line    <= l;
        frame_o <= f;
        ly = l - VsyncLines - VBack;
        w  = (ly == int'(short_line_i)) ? int'(width_i) - 4 : int'(width_i);
        px = c / 2;
        y  = 8'(px + 3 * ly + 17 * f);
        vsync_o <= l < VsyncLines;
        href_o  <= ly >= 0 && ly < int'(height_i) && c < 2 * w;
        if (ly >= 0 && ly < int'(height_i) && c < 2 * w) d_o <= ((c % 2 == 1) ^ yodd_i) ? ~y : y;
        else                                             d_o <= 8'h00;
      end
    end
  end

endmodule

// Block test for the camera capture at CAMERA_BASE and its frame buffer at
// FBUF_BASE, against the OV7670 model. The model runs from the block's own
// XCLK, or from an unrelated clock to check that sampling works when PCLK
// has no fixed relation to the system clock.
module tb_cam;
  logic        clk = 1'b0, rst_n = 1'b0;
  logic        req = 1'b0, we = 1'b0;
  logic [3:0]  be = '0;
  logic [31:0] addr = '0, wdata = '0;
  logic        rvalid, err;
  logic [31:0] rdata;

  always #10 clk = ~clk;

  `include "bus_tasks.svh"

  localparam logic [31:0] Base = soc_pkg::CAMERA_BASE, Fb = soc_pkg::FBUF_BASE;
  localparam logic [31:0] Ctrl = Base + 'h00, Status = Base + 'h04, Width = Base + 'h08,
                          Height = Base + 'h0C, Format = Base + 'h10, Timeout = Base + 'h14,
                          Lines = Base + 'h18, Frames = Base + 'h1C, Xclk = Base + 'h20,
                          LineLen = Base + 'h24;
  localparam int FbBytes = 76800;
  localparam logic [31:0] Done = 32'h2, TimeoutBit = 32'h4, ShortFrame = 32'h8,
                          LineErr = 32'h10, Overflow = 32'h20, Aborted = 32'h40;

  // One bus in the test, split into the two device ports by address.
  logic        reg_req, fb_req, reg_rvalid, fb_rvalid, fb_err, sel_fb_q;
  logic [31:0] reg_rdata, fb_rdata;
  assign fb_req  = req && (addr & ~32'h1_FFFF) == Fb;
  assign reg_req = req && (addr & ~32'hFFF) == Base;
  always @(posedge clk) sel_fb_q <= fb_req;
  assign rvalid = reg_rvalid | fb_rvalid;
  assign rdata  = sel_fb_q ? fb_rdata : reg_rdata;
  assign err    = sel_fb_q & fb_err;

  logic        xclk, pclk, href, vsync, async_sel = 1'b0, aclk = 1'b0;
  logic [7:0]  d;
  logic [15:0] cam_w = 16'd320, cam_h = 16'd240, cam_short = 16'hFFFF;
  logic        cam_yodd = 1'b0;
  int          cam_frame;
  // Delays are in the units of the 20-unit system clock period (20 ns).
  real         ahalf = 41.0;  // XCLK 82 ns, PCLK 164 ns: about 6.1 MHz
  always #(ahalf) aclk = ~aclk;

  cam_capture #(.FbBytes(FbBytes), .DefaultTimeout(32'd100_000_000)) dut (
    .clk_i          (clk),
    .rst_ni         (rst_n),
    .device_req_i   (reg_req),
    .device_addr_i  (addr),
    .device_we_i    (we),
    .device_be_i    (be),
    .device_wdata_i (wdata),
    .device_rvalid_o(reg_rvalid),
    .device_rdata_o (reg_rdata),
    .fb_req_i       (fb_req),
    .fb_addr_i      (addr),
    .fb_we_i        (we),
    .fb_be_i        (be),
    .fb_wdata_i     (wdata),
    .fb_rvalid_o    (fb_rvalid),
    .fb_rdata_o     (fb_rdata),
    .fb_err_o       (fb_err),
    .xclk_o         (xclk),
    .pclk_i         (pclk),
    .href_i         (href),
    .vsync_i        (vsync),
    .d_i            (d)
  );

  ov7670_model cam (
    .rst_ni      (rst_n),
    .xclk_i      (async_sel ? aclk : xclk),
    .width_i     (cam_w),
    .height_i    (cam_h),
    .short_line_i(cam_short),
    .yodd_i      (cam_yodd),
    .pclk_o      (pclk),
    .href_o      (href),
    .vsync_o     (vsync),
    .d_o         (d),
    .frame_o     (cam_frame),
    .pix_i       (8'h00),
    .pix_x_o     ( ),
    .pix_y_o     ( )
  );

  // The frame being captured: the model's frame number when capture starts
  // taking lines.
  int cap_frame = -1;
  always @(posedge clk) if (dut.state_q == 2'd2 && dut.vs_fall) cap_frame <= cam_frame;

  // XCLK: period XclkDiv system clocks while enabled.
  int xclk_hi = 0, xclk_lo = 0;
  logic xclk_q = 1'b0;
  always @(posedge clk) begin
    xclk_q <= xclk;
    if (!dut.xclk_en_q) begin
      xclk_hi <= 0;
      xclk_lo <= 0;
    end else if (rst_n && !async_sel) begin
      if (xclk) xclk_hi <= (xclk_q ? xclk_hi : 0) + 1;
      else      xclk_lo <= (!xclk_q ? xclk_lo : 0) + 1;
      if (xclk_q && !xclk) check(xclk_hi == 2, $sformatf("XCLK high for %0d clocks", xclk_hi));
      if (!xclk_q && xclk) check(xclk_lo == 2, $sformatf("XCLK low for %0d clocks", xclk_lo));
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

  task automatic wait_idle(input int limit);
    logic [31:0] r;
    int t = 0;
    do begin
      idle(50);
      bus_read(Ctrl, r);
      t++;
    end while (r[0] && t < limit);
    check(!r[0], "capture still busy");
  endtask

  function automatic logic [7:0] y_at(input int x, input int y, input int f);
    return 8'(x + 3 * y + 17 * f);
  endfunction

  // Check w x h pixels of the frame buffer; pixels of line short_line from
  // x >= w - 4 are not checked (the camera did not send them).
  task automatic check_frame(input int w, input int h, input int short_line, input string what);
    logic [31:0] r;
    int bad = 0;
    for (int i = 0; i < w * h && i < FbBytes; i += 4) begin
      bus_read(Fb + 32'(i), r);
      for (int k = 0; k < 4; k++) begin
        int x, y;
        x = (i + k) % w;
        y = (i + k) / w;
        if (y == short_line && x >= w - 4) continue;
        if (r[k*8 +: 8] != y_at(x, y, cap_frame)) begin
          if (bad < 4) check(0, $sformatf("%s: pixel (%0d, %0d) %h, expected %h", what, x, y,
                                          r[k*8 +: 8], y_at(x, y, cap_frame)));
          bad++;
        end
      end
    end
    check(bad == 0, $sformatf("%s: %0d bad pixels", what, bad));
  endtask

  task automatic capture(input int w, input int h);
    bus_write(Width, w);
    bus_write(Height, h);
    bus_write(Ctrl, 1);
  endtask

  logic [31:0] r;
  logic        e;

  initial begin
    idle(3);
    rst_n = 1'b1;
    idle(2);

    // Reset values.
    expect_reg(Status, 0, "STATUS after reset");
    expect_reg(Width, 320, "WIDTH after reset");
    expect_reg(Height, 240, "HEIGHT after reset");
    expect_reg(Format, 0, "FORMAT after reset");
    expect_reg(Timeout, 100_000_000, "TIMEOUT after reset");
    expect_reg(Xclk, 1, "XCLK after reset");
    expect_reg(Base + 'h28, 0, "unused offset");

    // Frame buffer port: writes and reads past the buffer fault.
    bus_access(1'b1, Fb, 32'h1234_5678, 4'hF, r, e);
    check(e, "no err on a frame buffer write");
    bus_access(1'b0, Fb + FbBytes, '0, 4'hF, r, e);
    check(e, "no err reading past the frame buffer");
    bus_access(1'b0, Fb + FbBytes - 4, '0, 4'hF, r, e);
    check(!e, "err reading the last frame buffer word");

    // Full 320 x 240 frame.
    capture(320, 240);
    expect_reg(Ctrl, 1, "not busy after CAPTURE");
    // Registers cannot change while busy, and CAPTURE is ignored.
    bus_write(Width, 64);
    bus_write(Ctrl, 1);
    expect_reg(Width, 320, "WIDTH written while busy");
    wait_idle(100000);
    expect_reg(Status, Done, "STATUS after a 320 x 240 frame");
    expect_reg(Lines, 240, "LINES");
    expect_reg(LineLen, 320, "LINE_LEN");
    expect_reg(Frames, 1, "FRAMES");
    check_frame(320, 240, -1, "320 x 240");

    // Smaller frames, both byte orders, at the block's own XCLK.
    cam_w = 64;
    cam_h = 12;
    for (int o = 0; o < 2; o++) begin
      cam_yodd = o[0];
      bus_write(Format, o);
      capture(64, 12);
      wait_idle(20000);
      expect_reg(Status, Done, $sformatf("STATUS, Y_ODD %0d", o));
      check_frame(64, 12, -1, $sformatf("64 x 12, Y_ODD %0d", o));
    end
    cam_yodd = 1'b0;
    bus_write(Format, 0);

    // Capturing fewer lines and pixels than the camera sends.
    capture(32, 5);
    wait_idle(20000);
    expect_reg(Status, Done | LineErr, "STATUS, WIDTH below the camera's");
    expect_reg(Lines, 5, "LINES with HEIGHT 5");
    begin
      // Rows are WIDTH apart: the 32 first pixels of each camera line.
      int bad = 0;
      for (int i = 0; i < 32 * 5; i += 4) begin
        bus_read(Fb + 32'(i), r);
        for (int k = 0; k < 4; k++)
          if (r[k*8 +: 8] != y_at((i + k) % 32, (i + k) / 32, cap_frame)) bad++;
      end
      check(bad == 0, $sformatf("cropped frame: %0d bad pixels", bad));
    end

    // A short line, and a frame with fewer lines than HEIGHT.
    cam_short = 3;
    capture(64, 12);
    wait_idle(20000);
    expect_reg(Status, Done | LineErr, "STATUS with a short line");
    check_frame(64, 12, 3, "frame with a short line");
    cam_short = 16'hFFFF;
    capture(64, 14);
    wait_idle(20000);
    expect_reg(Status, Done | ShortFrame, "STATUS with a short frame");
    expect_reg(Lines, 12, "LINES of a short frame");
    check_frame(64, 12, -1, "short frame");

    // Unrelated camera clock, slow and near the limit.
    async_sel = 1'b1;
    for (int s = 0; s < 3; s++) begin
      ahalf = (s == 0) ? 41.0 : (s == 1) ? 23.0 : 21.0;  // PCLK 6.1, 10.9, 11.9 MHz
      idle(2000);
      capture(64, 12);
      wait_idle(20000);
      expect_reg(Status, Done, $sformatf("STATUS, async PCLK case %0d", s));
      check_frame(64, 12, -1, $sformatf("async PCLK case %0d", s));
    end
    ahalf = 41.0;

    // Overflow: a frame larger than the buffer keeps the first FbBytes pixels.
    async_sel = 1'b0;
    cam_w = 320;
    cam_h = 250;
    capture(320, 250);
    wait_idle(100000);
    expect_reg(Status, Done | Overflow, "STATUS with a frame larger than the buffer");
    check_frame(320, 240, -1, "overflowing frame");

    // Timeout: no camera clock.
    cam_w = 64;
    cam_h = 12;
    bus_write(Width, 64);
    bus_write(Height, 12);
    bus_write(Xclk, 0);
    idle(100);
    check(!xclk, "XCLK running while off");
    bus_write(Timeout, 5000);
    bus_write(Ctrl, 1);
    idle(4900);
    expect_reg(Ctrl, 1, "timed out early");
    idle(200);
    expect_reg(Status, TimeoutBit, "STATUS after a timeout");
    bus_write(Xclk, 1);
    bus_write(Timeout, 100_000_000);

    // Abort.
    bus_write(Ctrl, 1);
    idle(300);
    bus_write(Ctrl, 2);
    expect_reg(Status, Aborted, "STATUS after ABORT");
    capture(64, 12);
    wait_idle(20000);
    expect_reg(Status, Done, "STATUS of a capture after ABORT");
    check_frame(64, 12, -1, "capture after ABORT");
    bus_read(Frames, r);
    check(r == 11, $sformatf("FRAMES %0d, expected 11", r));

    finish("tb_cam");
  end

  initial begin
    #2s;
    $display("FAIL tb_cam: timeout");
    $finish;
  end
endmodule

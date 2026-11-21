// Block test for the image loader (img_loader.sv), driving the real QSPI
// streamer into the flash model, with an image laid over the flash contents.
// A 2,048-word RAM model takes the loader's writes; the test plays the
// system watchdog (reset_i, then a 16-clock SoC reset).
module tb_reload;
  localparam int unsigned Words = 2048;
  localparam logic [31:0] Key = 32'h5AFE_C0DE;
  localparam logic [31:0] R = soc_pkg::RELOAD_BASE;
  localparam logic [31:0] Ctrl = R + 'h00, Flash = R + 'h04, Status = R + 'h08, Loads = R + 'h0C,
                          WordsR = R + 'h10, Crc = R + 'h14;
  localparam logic [23:0] Base = 24'h38_0000;

  logic clk = 1'b0, por_n = 1'b0, soc_n = 1'b1;
  always #10 clk = ~clk;

  // Register port of the loader, for bus_tasks.svh.
  logic        req = 0, we = 0;
  logic [3:0]  be = 0;
  logic [31:0] addr = 0, wdata = 0, rdata;
  logic        rvalid, err;
  assign err = 1'b0;
  `include "bus_tasks.svh"

  logic        reset_p = 0, busy, loaded;
  logic        q_req, q_we, q_rvalid;
  logic [31:0] q_addr, q_wdata, q_rdata;
  logic        m_req;
  logic [31:0] m_addr, m_wdata;

  img_loader #(.MemWords(Words)) dut (
    .clk_i(clk), .rst_ni(por_n), .soc_rst_ni(soc_n), .reset_i(reset_p),
    .busy_o(busy), .loaded_o(loaded),
    .q_req_o(q_req), .q_we_o(q_we), .q_addr_o(q_addr), .q_wdata_o(q_wdata),
    .q_rvalid_i(q_rvalid), .q_rdata_i(q_rdata),
    .m_req_o(m_req), .m_addr_o(m_addr), .m_wdata_o(m_wdata),
    .reg_req_i(req), .reg_addr_i(addr), .reg_we_i(we), .reg_be_i(be), .reg_wdata_i(wdata),
    .reg_rvalid_o(rvalid), .reg_rdata_o(rdata)
  );

  logic       sck, cs_n;
  logic [3:0] m_dq, m_oe, f_dq, f_oe, dq;
  for (genvar i = 0; i < 4; i++) begin : g_dq
    assign dq[i] = m_oe[i] ? m_dq[i] : f_oe[i] ? f_dq[i] : 1'b1;
  end

  // The streamer is on the SoC reset, as in the SoC.
  logic q_rst_n;
  assign q_rst_n = por_n & soc_n;
  qspi_stream u_qspi (
    .clk_i(clk), .rst_ni(q_rst_n),
    .device_req_i(q_req), .device_addr_i(q_addr), .device_we_i(q_we), .device_be_i(4'hF),
    .device_wdata_i(q_wdata), .device_rvalid_o(q_rvalid), .device_rdata_o(q_rdata),
    .sck_o(sck), .cs_no(cs_n), .dq_o(m_dq), .dq_oe_o(m_oe), .dq_i(dq)
  );
  qspi_flash_model flash (
    .rst_ni(por_n), .sck_i(sck), .cs_ni(cs_n), .dq_i(dq), .dq_o(f_dq), .dq_oe_o(f_oe)
  );

  // RAM model.
  logic [31:0] ram [Words];
  int          writes = 0, bad_writes = 0;
  always @(posedge clk) if (m_req) begin
    writes++;
    if (m_addr[1:0] != 0 || m_addr / 4 >= Words) bad_writes++;
    else ram[m_addr / 4] = m_wdata;
  end
  // Loader requests to the streamer only while it is busy.
  always @(posedge clk) if (por_n && q_req && !busy) check(0, "QSPI request while not busy");
  int loaded_pulses = 0;
  always @(posedge clk) if (loaded) loaded_pulses++;

  // --------------------------------------------------------------- image ---
  logic [31:0] payload [Words];

  function automatic logic [31:0] crc32(int n);
    logic [31:0] c = '1;
    for (int k = 0; k < n; k++)
      for (int i = 0; i < 32; i++) c = (c >> 1) ^ (32'hEDB8_8320 & {32{c[0] ^ payload[k][i]}});
    return ~c;
  endfunction

  // Put an image of n words into flash at offset off, with a given header.
  task automatic put_image(int off, logic [31:0] magic, logic [31:0] len, logic [31:0] crc, int n);
    logic [31:0] w;
    for (int k = 0; k < n + 3; k++) begin
      w = k == 0 ? magic : k == 1 ? len : k == 2 ? crc : payload[k - 3];
      for (int b = 0; b < 4; b++) flash.image[off + 4 * k + b] = w[8*b +: 8];
    end
    flash.image_len = off + 4 * (n + 3);
  endtask

  task automatic idle(int n);
    repeat (n) @(negedge clk);
  endtask

  task automatic expect_reg(input logic [31:0] a, input logic [31:0] exp, input string what);
    logic [31:0] r;
    bus_read(a, r);
    check(r == exp, $sformatf("%s: read %h, expected %h", what, r, exp));
  endtask

  // What the system watchdog does: pulse, then hold the SoC for 16 clocks.
  // Returns the clocks the loader stayed busy after the SoC reset ended.
  task automatic wdt_reset(output int busy_clocks, input bit expect_busy = 1);
    @(negedge clk);
    reset_p = 1; soc_n = 0;
    @(negedge clk);
    reset_p = 0;
    check(busy == expect_busy, "loader busy at the start of the reset");
    idle(15);
    soc_n = 1;
    busy_clocks = 0;
    while (busy && busy_clocks < 3_000_000) begin @(negedge clk); busy_clocks++; end
    check(!busy, "loader still busy after 3M clocks");
  endtask

  int t, w0;
  logic [31:0] r;

  initial begin
    for (int k = 0; k < Words; k++) begin payload[k] = $urandom(); ram[k] = 32'hDEAD_0000 | k; end
    idle(3);
    por_n = 1;
    idle(2);
    expect_reg(Ctrl, 1, "CTRL after reset: enabled");
    expect_reg(Flash, 32'(Base), "FLASH_ADDR after reset");
    expect_reg(Status, 0, "STATUS after reset");
    check(!busy, "busy at power-on: no reload without a watchdog reset");

    // No image (the flash holds something else): RAM untouched.
    wdt_reset(t);
    expect_reg(Status, 2, "STATUS: no image");
    check(writes == 0, "RAM written with no image");
    expect_reg(Loads, 0, "LOADS with no image");

    // A good 300-word image.
    put_image(0, 32'h494D_4731, 300, crc32(300), 300);
    wdt_reset(t);
    expect_reg(Status, 1, "STATUS: loaded");
    expect_reg(Loads, 1, "LOADS 1");
    expect_reg(WordsR, 300, "WORDS 300");
    expect_reg(Crc, crc32(300), "CRC register");
    check(writes == 300 && bad_writes == 0, $sformatf("%0d RAM writes, %0d bad", writes, bad_writes));
    for (int k = 0; k < 300; k++) check(ram[k] == payload[k], $sformatf("RAM word %0d %h, image %h", k, ram[k], payload[k]));
    check(ram[300] == (32'hDEAD_0000 | 300), "word past the image overwritten");
    check(loaded_pulses == 1, "one loaded pulse");
    // Fast read at SCK = clock / 2: 64 clocks a word.
    check(t < 300 * 70 + 2000, $sformatf("300 words took %0d clocks", t));

    // A wrong CRC: loaded but flagged, LOADS unchanged.
    payload[7] ^= 32'h10;
    w0 = writes;
    put_image(0, 32'h494D_4731, 300, crc32(300) ^ 32'h1, 300);
    wdt_reset(t);
    expect_reg(Status, 4, "STATUS: CRC mismatch");
    expect_reg(Loads, 1, "LOADS unchanged by a bad image");
    check(writes - w0 == 300, "bad-CRC image not written");
    check(loaded_pulses == 1, "loaded pulse for a bad image");

    // Too large, and zero length: refused before writing.
    w0 = writes;
    put_image(0, 32'h494D_4731, Words + 1, 0, 4);
    wdt_reset(t);
    expect_reg(Status, 3, "STATUS: too large");
    put_image(0, 32'h494D_4731, 0, 0, 4);
    wdt_reset(t);
    expect_reg(Status, 3, "STATUS: zero length");
    check(writes == w0, "oversized or empty image written");

    // A full-size image at another flash offset.
    for (int k = 0; k < Words; k++) payload[k] = $urandom();
    put_image(32'h1_0000 - 32'(Base) + 32'(Base), 32'h494D_4731, Words, crc32(Words), Words);
    bus_write(Flash, 32'(Base) + 32'h1_0000);
    wdt_reset(t);
    expect_reg(Status, 1, "STATUS: full-size image at a new offset");
    for (int k = 0; k < Words; k++) check(ram[k] == payload[k], $sformatf("full image word %0d", k));
    expect_reg(Loads, 2, "LOADS 2");

    // Disabled: a reset does nothing.
    w0 = writes;
    bus_write(Ctrl, 0);
    wdt_reset(t, 0);
    check(t == 0 && writes == w0, "loader ran while disabled");
    // LOCK: enable and offset frozen.
    bus_write(Ctrl, 3);
    bus_write(Ctrl, 0);
    bus_write(Flash, 0);
    expect_reg(Ctrl, 3, "CTRL locked");
    expect_reg(Flash, 32'(Base) + 32'h1_0000, "FLASH_ADDR locked");
    wdt_reset(t);
    expect_reg(Status, 1, "loads again once re-enabled and locked");

    // Power-on reset: back to defaults, no reload.
    por_n = 0; idle(2); por_n = 1; idle(2);
    check(!busy, "busy after power-on");
    expect_reg(Loads, 0, "LOADS after power-on");

    finish("tb_reload");
  end
endmodule

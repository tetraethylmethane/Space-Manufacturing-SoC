// Step/direction motion generator at soc_pkg::MOTION_BASE, for stepper drivers.
//
// Each axis runs a queue of segments. A segment is: COUNT steps, the first
// one INTERVAL clocks after the segment starts, and the interval changed by
// ADD (signed) after every step, which gives constant speed (ADD = 0) or
// linear acceleration. COUNT = 0 is a dwell of INTERVAL clocks with no steps.
// Segments follow each other with no gap: a segment starts on the clock its
// predecessor's last step (or dwell) ends. Nothing starts until CTRL.RUN is
// set, so axes loaded with RUN clear start together.
//
// Per axis n, registers at n * 0x20:
//   +0x00 INTERVAL  w   [23:0] clocks to the first step (min MinInterval)
//   +0x04 ADD       w   [15:0] signed change of the interval after each step
//   +0x08 PUSH      w   [15:0] COUNT, [31] DIR: queues INTERVAL, ADD, COUNT, DIR
//   +0x0C STATUS    r   [0] active, [1] queue full, [2] queue empty,
//                       [3] endstop stop (sticky), [4] push while full
//                       (sticky, the segment was dropped), [12:8] queue level
//                   w   write 1 to bit 3 or 4 to clear it
//   +0x10 POSITION  rw  signed step count, +1 per step with DIR = 1
//   +0x14 CONFIG    rw  [0] invert DIR pin, [1] stop on endstop,
//                       [2] endstop active high, [3] DIR that moves towards
//                       the endstop
//   +0x18 ENDSTOP   r   [0] endstop input, synchronised, after polarity
// Global:
//   +0x100 CTRL     rw  [0] RUN; write [1] = 1 to abort: every axis stops
//                       and every queue is emptied (positions are kept)
//   +0x104 ACTIVE   r   [NumAxes-1:0] active per axis
//   +0x108 ENABLE   rw  [NumAxes-1:0] driver enable outputs
//   +0x10C MODE     rw  [0] CoreXY: axes 0 and 1 are motors A and B of a
//                       CoreXY frame, X = A + B and Y = A - B in steps, and
//                       endstop inputs 0 and 1 are the X and Y endstops
// Other offsets read as 0.
//
// Endstops. Normally an axis with CONFIG[1] set stops, and its queue is
// emptied, when its endstop reads triggered while it moves in the CONFIG[3]
// direction. In CoreXY mode that rule cannot work for axes 0 and 1, because
// X and Y each move both motors. Instead, X and Y are watched as coordinates:
// while the X endstop reads triggered, a step that takes X further towards the
// endstop than it has been since the endstop triggered, and more than XyTol
// steps past the trigger point, stops both motors and empties both queues
// (Y likewise). CONFIG[1] and
// CONFIG[3] of axis 0 apply to X and those of axis 1 to Y; CONFIG[3] = 0
// means the endstop is at the minimum. Moves away, and moves along the wall
// in which A and B step together, are allowed. Writing POSITION of axis 0 or
// 1 sets the trigger point to the new coordinate.
//
// Pin timing: STEP is high for PulseCycles. DIR changes only while STEP is
// low, at least MinInterval - PulseCycles clocks before the next step.
module motion #(
  parameter int unsigned NumAxes     = 4,
  parameter int unsigned Depth       = 16,   // segments per axis queue
  parameter int unsigned PulseCycles = 125,  // 2.5 us at 50 MHz
  parameter int unsigned MinInterval = 250,  // 5 us: at most 200 k steps/s
  parameter int unsigned XyTol       = 0,    // CoreXY overtravel allowed past the trigger point, in steps
  parameter int unsigned AddrWidth   = 32,
  parameter int unsigned DataWidth   = 32,
  parameter int unsigned RegAddr     = 12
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

  output logic [NumAxes-1:0] step_o,
  output logic [NumAxes-1:0] dir_o,
  output logic [NumAxes-1:0] en_o,
  input  logic [NumAxes-1:0] endstop_i
);

  localparam int unsigned PtrW = $clog2(Depth);
  localparam int unsigned LvlW = PtrW + 1;
  localparam int unsigned PulseW = $clog2(PulseCycles + 1);

  typedef struct packed {
    logic               dir;
    logic [15:0]        count;
    logic signed [15:0] add;
    logic [23:0]        interval;
  } seg_t;

  // ---------------------------------------------------------------- bus ---

  logic [RegAddr-1:0] reg_addr;
  logic               wr, rd;
  logic [2:0]         axis_sel;  // axis for offsets below 0x100
  logic [2:0]         axis_reg;  // register within the axis block
  logic               axis_hit, glob_hit;

  assign reg_addr = device_addr_i[RegAddr-1:0];
  assign wr       = device_req_i &  device_we_i & (&device_be_i);
  assign rd       = device_req_i & ~device_we_i;
  assign axis_sel = reg_addr[7:5];
  assign axis_reg = reg_addr[4:2];
  assign axis_hit = (reg_addr[RegAddr-1:8] == '0) && (32'(axis_sel) < NumAxes);

  localparam int unsigned AxW = (NumAxes > 1) ? $clog2(NumAxes) : 1;
  logic [AxW-1:0] ax;  // axis_sel at the width the arrays need; valid when axis_hit
  assign ax = axis_sel[AxW-1:0];
  assign glob_hit = (reg_addr[RegAddr-1:4] == (RegAddr-4)'('h10));

  logic run_q, abort, corexy_q;
  logic [NumAxes-1:0] enable_q;

  assign abort = wr && glob_hit && reg_addr[3:2] == 2'd0 && device_wdata_i[1];

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      run_q    <= 1'b0;
      enable_q <= '0;
      corexy_q <= 1'b0;
    end else if (wr && glob_hit) begin
      if (reg_addr[3:2] == 2'd0) run_q    <= device_wdata_i[0];
      if (reg_addr[3:2] == 2'd2) enable_q <= device_wdata_i[NumAxes-1:0];
      if (reg_addr[3:2] == 2'd3) corexy_q <= device_wdata_i[0];
    end
  end
  assign en_o = enable_q;

  // Per-axis state visible to the bus, driven from inside each axis.
  logic [NumAxes-1:0] active, es_hit, overflow, es_in;
  logic [LvlW-1:0]    level    [NumAxes];
  logic [31:0]        position [NumAxes];
  logic [3:0]         cfg      [NumAxes];

  // ------------------------------------------------------ CoreXY endstops ---

  // X = A + B and Y = A - B, one bit wider than a position. While an endstop
  // reads clear, its limit follows the coordinate, so on the clock it
  // triggers the limit holds the coordinate it triggered at.
  // Each coordinate also keeps the furthest point it has reached towards its
  // endstop since the endstop triggered.
  logic signed [32:0] xy_now [2], xy_lim_q [2], xy_ext_q [2];
  logic               pos_wr_q;
  logic               xy_stop;
  logic [1:0]         xy_over, xy_deeper;

  assign xy_now[0] = $signed({position[0][31], position[0]}) + $signed({position[1][31], position[1]});
  assign xy_now[1] = $signed({position[0][31], position[0]}) - $signed({position[1][31], position[1]});

  // A coordinate is over when it goes past the furthest point it had reached
  // and more than XyTol past the trigger point. Steps of A and B that do not
  // move it further (a move along the wall, even with the two motors a few
  // clocks apart) are allowed. Each attempt to drive further in stops one
  // step past where the last one stopped. The clock after a POSITION write is
  // skipped, because the coordinate jumps then.
  // XyTol as a signed value: an unsigned operand would make the compare
  // below unsigned, and a coordinate crossing 0 past a trigger point at or
  // above 0 would then never count as over.
  localparam logic signed [32:0] XyTolS = 33'(XyTol);

  for (genvar c = 0; c < 2; c++) begin : g_xy_over
    assign xy_deeper[c] = cfg[c][3] ? (xy_now[c] > xy_ext_q[c]) : (xy_now[c] < xy_ext_q[c]);
    assign xy_over[c]   = corexy_q && cfg[c][1] && es_in[c] && !pos_wr_q && xy_deeper[c] &&
                          (cfg[c][3] ? (xy_now[c] > xy_lim_q[c] + XyTolS)
                                     : (xy_now[c] < xy_lim_q[c] - XyTolS));
  end
  assign xy_stop = |xy_over;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      pos_wr_q <= 1'b0;
      xy_lim_q <= '{default: '0};
      xy_ext_q <= '{default: '0};
    end else begin
      pos_wr_q <= wr && axis_hit && axis_reg == 3'd4 && axis_sel < 3'd2;
      for (int c = 0; c < 2; c++) begin
        if (!es_in[c] || pos_wr_q) begin
          xy_lim_q[c] <= xy_now[c];
          xy_ext_q[c] <= xy_now[c];
        end else if (xy_deeper[c]) begin
          xy_ext_q[c] <= xy_now[c];
        end
      end
    end
  end

  // ---------------------------------------------------------------- axes ---

  for (genvar a = 0; a < NumAxes; a++) begin : g_axis
    logic sel;
    assign sel = axis_hit && (32'(axis_sel) == a);

    logic [23:0]        stage_int_q;
    logic signed [15:0] stage_add_q;
    logic [3:0]         cfg_q;
    logic signed [31:0] pos_q;
    logic               es_hit_q, ovf_q;

    // Queue in LUT RAM: no reset on the storage, and a plain vector array so
    // synthesis maps it to distributed RAM rather than flip-flops.
    (* ram_style = "distributed" *) logic [$bits(seg_t)-1:0] mem [Depth];
    logic [PtrW-1:0] wptr_q, rptr_q;
    logic [LvlW-1:0] level_q;
    logic            push, pop, flush, full, empty;
    seg_t            head;

    assign full  = (level_q == LvlW'(Depth));
    assign empty = (level_q == '0);
    assign head  = seg_t'(mem[rptr_q]);
    assign push  = wr && sel && axis_reg == 3'd2;

    always_ff @(posedge clk_i) begin
      if (push && !full && !flush) begin
        mem[wptr_q] <= {device_wdata_i[31], device_wdata_i[15:0], stage_add_q, stage_int_q};
      end
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        wptr_q  <= '0;
        rptr_q  <= '0;
        level_q <= '0;
      end else if (flush) begin
        wptr_q  <= '0;
        rptr_q  <= '0;
        level_q <= '0;
      end else begin
        if (push && !full) wptr_q <= wptr_q + 1'b1;
        if (pop)           rptr_q <= rptr_q + 1'b1;
        level_q <= level_q + LvlW'(push && !full) - LvlW'(pop);
      end
    end

    // Endstop input: synchronise, then apply polarity.
    logic [1:0] es_sync_q;
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) es_sync_q <= '0;
      else         es_sync_q <= {es_sync_q[0], endstop_i[a]};
    end
    assign es_in[a] = es_sync_q[1] ~^ cfg_q[2];

    // Segment execution.
    logic               active_q, dir_q, dir_pin_q, step_q;
    logic [23:0]        timer_q;
    logic [24:0]        cur_q;    // current interval, one bit wider for ADD
    logic [15:0]        left_q;   // steps left in this segment
    logic signed [15:0] add_q;
    logic [PulseW-1:0]  pulse_q;
    logic               expire, last, load, es_stop, es_stop_own;
    logic [24:0]        next_int;

    assign expire  = active_q && timer_q == 24'd1;
    assign last    = (left_q <= 16'd1);
    // Start the next segment on the clock the current one ends, or when idle.
    assign load    = run_q && !empty && (!active_q || (expire && last));
    assign pop     = load && !flush;
    assign es_stop_own = cfg_q[1] && es_in[a] && active_q && (dir_q == cfg_q[3]);
    if (a < 2) begin : g_xy_axis
      // In CoreXY mode the X and Y rule replaces the per-axis one on A and B.
      assign es_stop = corexy_q ? xy_stop : es_stop_own;
    end else begin : g_own_axis
      assign es_stop = es_stop_own;
    end
    assign flush   = abort || es_stop;

    // Interval after a step, kept within [MinInterval, 2^24 - 1].
    always_comb begin
      next_int = cur_q + {{9{add_q[15]}}, add_q};
      if (add_q[15] && next_int > cur_q)                 next_int = 25'(MinInterval);
      else if (next_int < 25'(MinInterval))              next_int = 25'(MinInterval);
      else if (next_int > 25'h0FF_FFFF)                  next_int = 25'h0FF_FFFF;
    end

    function automatic logic [23:0] clamp_start(logic [23:0] i);
      return (i < 24'(MinInterval)) ? 24'(MinInterval) : i;
    endfunction

    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        active_q  <= 1'b0;
        dir_q     <= 1'b0;
        dir_pin_q <= 1'b0;
        step_q    <= 1'b0;
        timer_q   <= '0;
        cur_q     <= '0;
        left_q    <= '0;
        add_q     <= '0;
        pulse_q   <= '0;
        pos_q     <= '0;
      end else begin
        // STEP pulse width.
        if (pulse_q != '0) begin
          pulse_q <= pulse_q - 1'b1;
          if (pulse_q == PulseW'(1)) step_q <= 1'b0;
        end
        // DIR pin follows the segment's DIR, but only while STEP is low.
        if (!step_q) dir_pin_q <= dir_q ^ cfg_q[0];

        if (flush) begin
          active_q <= 1'b0;
        end else begin
          if (active_q && !expire) timer_q <= timer_q - 24'd1;

          if (expire && left_q != '0) begin
            step_q   <= 1'b1;
            pulse_q  <= PulseW'(PulseCycles);
            pos_q    <= pos_q + (dir_q ? 32'sd1 : -32'sd1);
            left_q   <= left_q - 16'd1;
            cur_q    <= next_int;
            timer_q  <= next_int[23:0];
          end
          if (expire && last) active_q <= 1'b0;

          if (load) begin
            active_q <= 1'b1;
            dir_q    <= head.dir;
            left_q   <= head.count;
            add_q    <= head.add;
            cur_q    <= {1'b0, clamp_start(head.interval)};
            timer_q  <= clamp_start(head.interval);
          end
        end

        if (wr && sel && axis_reg == 3'd4) pos_q <= $signed(device_wdata_i);
      end
    end

    assign step_o[a] = step_q;
    assign dir_o[a]  = dir_pin_q;
    assign active[a]   = active_q;
    assign level[a]    = level_q;
    assign position[a] = pos_q;
    assign cfg[a]      = cfg_q;
    assign es_hit[a]   = es_hit_q;
    assign overflow[a] = ovf_q;

    // Bus-written per-axis registers and sticky flags.
    always_ff @(posedge clk_i or negedge rst_ni) begin
      if (!rst_ni) begin
        stage_int_q <= '0;
        stage_add_q <= '0;
        cfg_q       <= '0;
        es_hit_q    <= 1'b0;
        ovf_q       <= 1'b0;
      end else begin
        if (wr && sel && axis_reg == 3'd0) stage_int_q <= device_wdata_i[23:0];
        if (wr && sel && axis_reg == 3'd1) stage_add_q <= device_wdata_i[15:0];
        if (wr && sel && axis_reg == 3'd5) cfg_q       <= device_wdata_i[3:0];
        if (wr && sel && axis_reg == 3'd3) begin
          if (device_wdata_i[3]) es_hit_q <= 1'b0;
          if (device_wdata_i[4]) ovf_q    <= 1'b0;
        end
        if (es_stop)      es_hit_q <= 1'b1;
        if (push && full) ovf_q    <= 1'b1;
      end
    end

    logic [24:0] unused_next_int;
    assign unused_next_int = next_int;
  end

  // ------------------------------------------------------------ read data ---

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      device_rvalid_o <= 1'b0;
      device_rdata_o  <= '0;
    end else begin
      device_rvalid_o <= device_req_i;
      device_rdata_o  <= '0;
      if (rd && axis_hit) begin
        unique case (axis_reg)
          3'd3: device_rdata_o <= {19'b0, 5'(level[ax]), 3'b0, overflow[ax],
                                   es_hit[ax], level[ax] == '0,
                                   level[ax] == LvlW'(Depth), active[ax]};
          3'd4: device_rdata_o <= position[ax];
          3'd5: device_rdata_o <= {28'b0, cfg[ax]};
          3'd6: device_rdata_o <= {31'b0, es_in[ax]};
          default: device_rdata_o <= '0;
        endcase
      end else if (rd && glob_hit) begin
        unique case (reg_addr[3:2])
          2'd0: device_rdata_o <= {31'b0, run_q};
          2'd1: device_rdata_o <= 32'(active);
          2'd2: device_rdata_o <= 32'(enable_q);
          2'd3: device_rdata_o <= {31'b0, corexy_q};
          default: device_rdata_o <= '0;
        endcase
      end
    end
  end

  logic [AddrWidth-1-RegAddr:0] unused_device_addr;
  logic [1:0]                   unused_reg_addr;
  assign unused_device_addr = device_addr_i[AddrWidth-1:RegAddr];
  assign unused_reg_addr    = reg_addr[1:0];

endmodule

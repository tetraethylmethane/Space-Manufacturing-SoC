// Printer plant model for software-in-the-loop simulation (sim_printer target).
//
// The firmware sees only the pins, as on the board: STEP/DIR/EN to the
// stepper drivers, the heater PWM outputs, the endstops, two MAX6675
// thermocouple converters on SPI and the bed and chamber thermistors on the
// XADC. Values are the targets of doc/chip-printer-spec.md and are to be
// replaced by measured ones (doc/printer-checklist.md).
//
// Motion: CoreXY, A = X + Y and B = X - Y in motor steps, 80 steps/mm on A
// and B, 400 on Z, 93 on E. DIR = 1 counts up. Steps while a driver is
// disabled are ignored and counted. A motor stepped faster than StallRate,
// or whose step rate jumps by more than MaxJump from one step to the next
// (a start or speed-up without acceleration), loses the step. The X, Y and Z
// minimum endstops read high (triggered) at or below 0 mm; driving 2 mm past
// one, or past the build volume, is a crash.
// Motion runs in real time.
//
// Thermal: one lumped node per heater, C dT/dt = P * duty - (T - Tamb) / R,
// updated every UpdateClocks from the heater pin's high time. Thermal time
// runs +printer_speedup times faster than the clock (default 1000), so a
// heat-up of a minute takes tens of milliseconds of simulated time. Firmware
// run against it must scale its heater PWM period and control rates by the
// same factor; tuning done this way checks the control logic, not the gains.
//
// Sensors:
//   - MAX6675 x 2 (CS0, CS1): 16-bit word, bit 15 zero, bits 14:3 the
//     temperature in 0.25 C steps, bit 2 open thermocouple. SO follows CS
//     falling and each SCK falling edge (read on the rising edge, SPI mode 0).
//     A conversion takes 0.22 s of plant time; a read before it is done
//     returns the previous value. SCK high or low shorter than 100 ns, or CS
//     falling less than 100 ns before the first SCK edge, counts as a timing
//     error. Thermocouple 1 reads 0.5 C above thermocouple 0.
//   - NTC thermistors, 100 k at 25 C, B 3950, in a divider with 4.7 k from a
//     1.0 V reference, so V = Rt / (Rt + 4.7 k): about 0.96 V at 25 C, 0.84 V
//     at 60 C and 0.53 V at 110 C. Open reads 1.0 V (code 4095), short 0 V.
//
// Faults, from +printer_fault=<name> at cycle +printer_fault_at=<n> (default
// 0): hotend_heater_open (no heat), hotend_runaway (heater stuck on), tc0_open,
// tc1_drift (+25 C), bed_ntc_open, bed_ntc_short, x_endstop_wire (reads
// triggered), x_skip (motor A loses one step in ten: a layer shift),
// under_extrusion (a bead half as wide: a thinner line in the image).
//
// Camera: a top-down 320 x 240 image at 4 px/mm, of the window from
// (+printer_cam_x0, +printer_cam_y0) mm (default 0, 0), so 80 x 60 mm. The
// bed is dark with a faint texture. Each extruder step credits 0.32 mm of
// bead (1/93 mm of 1.75 mm filament as a 0.4 x 0.2 mm bead), and every A or
// B step with credit left lays a 0.4 mm bright line at the nozzle and uses
// the distance moved. Without the LED ring (PWM channel 15) the image is a
// quarter as bright. Each layer stacked on a pixel makes it brighter (144 for
// one layer, +16 a layer, up to 240), as the LED ring lights a taller stack
// more. The carriage hides a square of 2 x +printer_head_mm
// (default 15 mm) around the nozzle, so the head must be parked out of view
// for a capture. The camera model reads it through cam_x_i, cam_y_i.
//
// +printer_motion_speedup=<n> (default 1) lets a motor follow n times its
// real step rate before it stalls, for firmware that runs its moves n times
// faster in simulation, as with the thermal speedup. Motion itself is not
// rescaled.
//
// +printer_rig holds the Y and Z endstops triggered, as on the one-motor
// bench rig of doc/test-plan-motor-vacuum.md, where those inputs are tied to
// the triggered level so that G28 completes with only the X endstop fitted.
//
// +printer_t0_hot, +printer_t0_bed, +printer_t0_chamber (C) set the start
// temperatures, for runs that skip the heat-up.
//
// +printer_trace=<file> writes a CSV line every +printer_log=<clocks>
// (default 250,000). A summary is printed when the simulation ends.
module printer_model #(
  parameter real ClkHz        = 50.0e6,
  parameter int  UpdateClocks = 500
) (
  input  logic        clk_i,
  input  logic        rst_ni,
  // Stepper drivers: channels 0-3 are motors A, B, Z, E.
  input  logic [3:0]  step_i,
  input  logic [3:0]  dir_i,
  input  logic [3:0]  en_i,
  // Heater switches: hot end, bed, chamber.
  input  logic [2:0]  heater_i,
  // SPI to the two MAX6675.
  input  logic        sck_i,
  input  logic [1:0]  cs_ni,
  output logic        miso_o,
  // Endstops X, Y, Z minimum, high when triggered.
  output logic [2:0]  endstop_o,
  // XADC codes of the bed (VAUX0) and chamber (VAUX8) thermistors.
  output logic [11:0] bed_code_o,
  output logic [11:0] chamber_code_o,
  // Camera: LED ring, and the pixel the camera model asks for.
  input  logic        led_i,
  input  int          cam_x_i,
  input  int          cam_y_i,
  output logic [7:0]  cam_pix_o
);

  // ------------------------------------------------------------ settings ---

  localparam real StepsPerMmAB = 80.0;
  localparam real StepsPerMmZ  = 400.0;
  localparam real StepsPerMmE  = 93.0;
  localparam real MaxX = 120.0, MaxY = 120.0, MaxZ = 100.0;
  localparam real StallRate = 30000.0;  // steps/s a motor can follow
  localparam int  StallClocks = int'(ClkHz / StallRate);
  // A motor at rest starts, and a running one speeds up, by at most MaxJump
  // steps/s from one step to the next (62 mm/s on A or B); a bigger jump
  // loses the step. Firmware without acceleration hits this on fast moves.
  localparam real MaxJump = 5000.0;
  localparam real MinExtrudeC = 170.0;

  localparam real Tamb = 25.0;
  // Hot end, bed, chamber: heater power (W), loss to ambient (K/W), capacity (J/K).
  localparam real PHot = 40.0,  RHot = 8.0, CHot = 7.5;     // tau 60 s, at most 345 C
  localparam real PBed = 100.0, RBed = 0.9, CBed = 200.0;   // tau 180 s, at most 115 C
  localparam real PCh  = 80.0,  RCh  = 0.6, CCh  = 1000.0;  // tau 600 s, at most 73 C

  localparam real NtcR25 = 100.0e3, NtcB = 3950.0, NtcRp = 4.7e3;
  localparam real ConvS = 0.22;     // MAX6675 conversion time
  localparam int  MinHalf = int'(100.0e-9 * ClkHz);  // 100 ns

  real   speedup = 1000.0;
  real   x0 = 2.0, y0 = 2.0, z0 = 0.3;
  real   cam_x0 = 0.0, cam_y0 = 0.0;
  real   head_mm = 15.0;
  int    motion_speedup = 1;
  longint stall_clocks = longint'(StallClocks);
  string fault = "";
  longint fault_at = 0;
  bit rig = 1'b0;
  int    trace_fd = 0;
  longint log_clocks = 250000;

  initial begin
    string s;
    real r;
    longint n;
    if ($value$plusargs("printer_speedup=%f", r)) speedup = r;
    if ($value$plusargs("printer_x0=%f", r)) x0 = r;
    if ($value$plusargs("printer_y0=%f", r)) y0 = r;
    if ($value$plusargs("printer_z0=%f", r)) z0 = r;
    if ($value$plusargs("printer_cam_x0=%f", r)) cam_x0 = r;
    if ($value$plusargs("printer_cam_y0=%f", r)) cam_y0 = r;
    if ($value$plusargs("printer_head_mm=%f", r)) head_mm = r;
    if ($value$plusargs("printer_motion_speedup=%d", n)) begin
      motion_speedup = int'(n);
      stall_clocks = longint'(ClkHz / (StallRate * real'(n)));
    end
    if ($value$plusargs("printer_fault=%s", s)) fault = s;
    if ($value$plusargs("printer_fault_at=%d", n)) fault_at = n;
    if ($test$plusargs("printer_rig")) rig = 1'b1;
    if ($value$plusargs("printer_log=%d", n)) log_clocks = n;
    if ($value$plusargs("printer_trace=%s", s)) begin
      trace_fd = $fopen(s, "w");
      $fwrite(trace_fd, "cycle,plant_s,x_mm,y_mm,z_mm,e_mm,t_hot,t_bed,t_ch,");
      $fwrite(trace_fd, "duty_hot,duty_bed,duty_ch,endstops\n");
    end
    $display("printer: model on, speedup %0.0f, motion speedup %0d, start X %0.2f Y %0.2f Z %0.2f mm%s%s",
             speedup, motion_speedup, x0, y0, z0, fault == "" ? "" : ", fault ", fault);
  end

  // The plant has no reset: a SoC reset does not move the carriage or cool
  // the heaters.
  logic unused_rst;
  assign unused_rst = rst_ni;

  longint cycle = 0;
  always @(posedge clk_i) cycle <= cycle + 1;

  function automatic bit fault_on(string name);
    return fault == name && cycle >= fault_at;
  endfunction

  // -------------------------------------------------------------- motion ---

  longint pos [4];
  longint last_step [4];
  int     ignored_steps = 0, stalls = 0, skipped = 0, crashes = 0, cold_extrude = 0;
  logic [3:0] step_q;
  bit     crashed_q = 1'b0;

  real x_mm, y_mm, z_mm, e_mm;
  always_comb begin
    x_mm = real'(pos[0] + pos[1]) / (2.0 * StepsPerMmAB);
    y_mm = real'(pos[0] - pos[1]) / (2.0 * StepsPerMmAB);
    z_mm = real'(pos[2]) / StepsPerMmZ;
    e_mm = real'(pos[3]) / StepsPerMmE;
  end

  initial begin
    pos[0] = longint'((x0 + y0) * StepsPerMmAB);
    pos[1] = longint'((x0 - y0) * StepsPerMmAB);
    pos[2] = longint'(z0 * StepsPerMmZ);
    pos[3] = 0;
    for (int i = 0; i < 4; i++) last_step[i] = -longint'(StallClocks);
  end

  real t_hot = Tamb, t_bed = Tamb, t_ch = Tamb;
  initial begin
    real r;
    // Start temperatures, for runs that skip the heat-up.
    if ($value$plusargs("printer_t0_hot=%f", r)) t_hot = r;
    if ($value$plusargs("printer_t0_bed=%f", r)) t_bed = r;
    if ($value$plusargs("printer_t0_chamber=%f", r)) t_ch = r;
  end
  int  a_steps = 0;

  // Bead credit (mm of line still to lay) from the extruder steps, used up by
  // the A and B steps: 1/160 mm of path per motor step, which is exact for X
  // and Y moves (both motors step together, 1/80 mm).
  localparam real BeadPerE = 0.323;
  localparam real StepPath = 1.0 / 160.0;
  real bead = 0.0;

  longint last_gap [4] = '{default: longint'(1) <<< 40};
  // Step rates in real time: in simulation the firmware runs its moves
  // motion_speedup times faster.
  function automatic bit speed_jump(longint gap, longint prev);
    real now_r, prev_r;
    now_r  = ClkHz / (real'(gap) * real'(motion_speedup));
    prev_r = ClkHz / (real'(prev) * real'(motion_speedup));
    if (prev_r < 100.0) prev_r = 0.0;  // at rest
    return now_r - prev_r > MaxJump;
  endfunction

  always @(posedge clk_i) begin
    automatic real b = bead;
    step_q <= step_i;
    for (int i = 0; i < 4; i++) begin
      if (step_i[i] && !step_q[i]) begin
        if (!en_i[i]) begin
          ignored_steps <= ignored_steps + 1;
        end else if (cycle - last_step[i] < stall_clocks) begin
          stalls <= stalls + 1;
        end else if (speed_jump(cycle - last_step[i], last_gap[i])) begin
          stalls <= stalls + 1;
        end else if (i == 0 && fault_on("x_skip") && (a_steps % 10) == 9) begin
          skipped <= skipped + 1;
          a_steps <= a_steps + 1;
        end else begin
          pos[i] <= pos[i] + (dir_i[i] ? 1 : -1);
          if (i == 0) a_steps <= a_steps + 1;
          if (i < 2 && b > 0.0) begin
            lay_bead(x_mm, y_mm);
            b = b - StepPath;
          end
          if (i == 3 && dir_i[3]) begin
            b = b + BeadPerE;
            if (b > 1.0) b = 1.0;
          end
          if (i == 3 && dir_i[3] && t_hot < MinExtrudeC) cold_extrude <= cold_extrude + 1;
        end
        last_step[i] <= cycle;
        last_gap[i] <= cycle - last_step[i];
      end
    end
    bead <= b;
  end

  logic crash;
  assign crash = x_mm < -2.0 || y_mm < -2.0 || z_mm < -2.0 ||
                 x_mm > MaxX || y_mm > MaxY || z_mm > MaxZ;
  always @(posedge clk_i) begin
    crashed_q <= crash;
    if (crash && !crashed_q) begin
      crashes <= crashes + 1;
      $display("printer: crash at cycle %0d, X %0.3f Y %0.3f Z %0.3f mm", cycle, x_mm, y_mm, z_mm);
    end
  end

  assign endstop_o[0] = x_mm <= 0.0 || fault_on("x_endstop_wire");
  assign endstop_o[1] = y_mm <= 0.0 || rig;
  assign endstop_o[2] = z_mm <= 0.0 || rig;

  // ------------------------------------------------------------- thermal ---

  int  cnt = 0;
  int  high [3] = '{0, 0, 0};
  real duty [3] = '{0.0, 0.0, 0.0};
  real plant_s = 0.0;

  always @(posedge clk_i) begin
    automatic logic [2:0] h = heater_i;
    if (fault_on("hotend_heater_open")) h[0] = 1'b0;
    if (fault_on("hotend_runaway")) h[0] = 1'b1;
    for (int i = 0; i < 3; i++) high[i] <= high[i] + int'(h[i]);
    cnt <= cnt + 1;
    if (cnt == UpdateClocks - 1) begin
      automatic real dt = speedup * real'(UpdateClocks) / ClkHz;
      automatic real d0 = real'(high[0] + int'(h[0])) / real'(UpdateClocks);
      automatic real d1 = real'(high[1] + int'(h[1])) / real'(UpdateClocks);
      automatic real d2 = real'(high[2] + int'(h[2])) / real'(UpdateClocks);
      duty[0] <= d0;
      duty[1] <= d1;
      duty[2] <= d2;
      t_hot   <= t_hot + dt * (PHot * d0 - (t_hot - Tamb) / RHot) / CHot;
      t_bed   <= t_bed + dt * (PBed * d1 - (t_bed - Tamb) / RBed) / CBed;
      t_ch    <= t_ch  + dt * (PCh  * d2 - (t_ch  - Tamb) / RCh)  / CCh;
      plant_s <= plant_s + dt;
      cnt <= 0;
      for (int i = 0; i < 3; i++) high[i] <= 0;
    end
  end

  function automatic logic [11:0] ntc_code(real t_c);
    real rt, v;
    rt = NtcR25 * $exp(NtcB * (1.0 / (t_c + 273.15) - 1.0 / 298.15));
    v  = rt / (rt + NtcRp);
    if (v * 4096.0 >= 4095.0) return 12'd4095;
    return 12'(int'(v * 4096.0));
  endfunction

  always_comb begin
    bed_code_o = fault_on("bed_ntc_open") ? 12'd4095 :
                 fault_on("bed_ntc_short") ? 12'd0 : ntc_code(t_bed);
    chamber_code_o = ntc_code(t_ch);
  end

  // ------------------------------------------------------------- MAX6675 ---

  logic [15:0] shift_q [2];
  longint      last_conv [2] = '{-1, -1};  // cycle of the last CS rise
  logic [11:0] held [2] = '{12'd100, 12'd102};  // 25 C until the first conversion
  logic [1:0]  cs_q;
  logic        sck_q;
  int          sck_time = 0, cs_time [2] = '{0, 0};
  int          spi_errs = 0, tc_reads [2] = '{0, 0};

  function automatic logic [11:0] tc_code(int n);
    real t;
    t = t_hot + (n == 1 ? 0.5 : 0.0) + (n == 1 && fault_on("tc1_drift") ? 25.0 : 0.0);
    if (t < 0.0) t = 0.0;
    if (t > 1023.75) t = 1023.75;
    return 12'(int'(t * 4.0));
  endfunction

  always @(posedge clk_i) begin
    cs_q  <= cs_ni;
    sck_q <= sck_i;
    sck_time <= (sck_i != sck_q) ? 1 : sck_time + 1;
    for (int n = 0; n < 2; n++) begin
      cs_time[n] <= (cs_ni[n] != cs_q[n]) ? 1 : cs_time[n] + 1;
      if (!cs_ni[n] && cs_q[n]) begin  // CS falling: latch a word
        automatic logic [11:0] code = held[n];
        if (last_conv[n] < 0 || real'(cycle - last_conv[n]) * speedup / ClkHz >= ConvS) begin
          code = tc_code(n);
          held[n] <= code;
        end
        shift_q[n] <= {1'b0, code, (n == 0 && fault_on("tc0_open")), 2'b00};
        tc_reads[n] <= tc_reads[n] + 1;
      end else if (cs_ni[n] && !cs_q[n]) begin  // CS rising: a new conversion starts
        last_conv[n] <= cycle;
      end else if (!cs_ni[n] && sck_q && !sck_i) begin  // SCK falling: next bit
        shift_q[n] <= {shift_q[n][14:0], 1'b0};
      end
      if (!cs_ni[n] && sck_i != sck_q) begin
        if (sck_time < MinHalf) spi_errs <= spi_errs + 1;
        if (sck_i && cs_time[n] < MinHalf) spi_errs <= spi_errs + 1;
      end
    end
  end

  assign miso_o = !cs_ni[0] ? shift_q[0][15] : !cs_ni[1] ? shift_q[1][15] : 1'b0;

  // -------------------------------------------------------------- camera ---

  localparam int  CamW = 320, CamH = 240;
  localparam real PxPerMm = 4.0;
  logic [7:0] image [CamW * CamH];

  initial begin
    for (int y = 0; y < CamH; y++)
      for (int x = 0; x < CamW; x++) image[y * CamW + x] = 8'(40 + ((x ^ y) & 7));
  end

  // A 0.4 mm bead is 1.6 px wide: two pixels by two at the nozzle, or one by
  // one with under_extrusion.
  // Bead height in layers per pixel: the LED ring lights the top of a
  // taller stack more, so each layer adds 16 to the brightness, from 144 for
  // one layer to 240 for seven or more.
  logic [2:0] hgt [CamW * CamH];
  int         zl [CamW * CamH];
  initial for (int i = 0; i < CamW * CamH; i++) begin
    hgt[i] = 3'd0;
    zl[i]  = -1;
  end

  task automatic lay_px(int px, int py);
    logic [16:0] i;
    int zc, h;
    if (px >= 0 && px < CamW && py >= 0 && py < CamH) begin
      i  = 17'(py * CamW + px);
      zc = int'(z_mm * 100.0);
      if (zc > zl[i]) begin
        zl[i] <= zc;
        if (hgt[i] != 3'd7) hgt[i] <= hgt[i] + 3'd1;
        h = int'(hgt[i]);
        if (h > 6) h = 6;
        image[i] <= 8'(144 + 16 * h);
      end
    end
  endtask

  task automatic lay_bead(real x, real y);
    int px, py;
    px = int'($floor((x - cam_x0) * PxPerMm));
    py = int'($floor((y - cam_y0) * PxPerMm));
    lay_px(px, py);
    if (!fault_on("under_extrusion")) begin
      lay_px(px + 1, py);
      lay_px(px, py + 1);
      lay_px(px + 1, py + 1);
    end
  endtask

  // The carriage, seen from above, hides a square of 2 x head_mm around the
  // nozzle, so the firmware must park it out of view before a capture.
  real cam_bx, cam_by;
  always_comb begin
    cam_pix_o = 8'h00;
    cam_bx = cam_x0 + (real'(cam_x_i) + 0.5) / PxPerMm;
    cam_by = cam_y0 + (real'(cam_y_i) + 0.5) / PxPerMm;
    if (cam_x_i >= 0 && cam_x_i < CamW && cam_y_i >= 0 && cam_y_i < CamH) begin
      cam_pix_o = led_i ? image[cam_y_i * CamW + cam_x_i] : image[cam_y_i * CamW + cam_x_i] >> 2;
      if (cam_bx > x_mm - head_mm && cam_bx < x_mm + head_mm &&
          cam_by > y_mm - head_mm && cam_by < y_mm + head_mm) cam_pix_o = 8'd15;
    end
  end

  // --------------------------------------------------------------- trace ---

  always @(posedge clk_i) begin
    if (trace_fd != 0 && log_clocks > 0 && cycle % log_clocks == 0) begin
      $fwrite(trace_fd, "%0d,%0.3f,%0.3f,%0.3f,%0.3f,%0.3f,%0.2f,%0.2f,%0.2f,%0.3f,%0.3f,%0.3f,%0d\n",
              cycle, plant_s, x_mm, y_mm, z_mm, e_mm, t_hot, t_bed, t_ch,
              duty[0], duty[1], duty[2], endstop_o);
    end
  end

  final begin
    $display("printer: end at cycle %0d, plant time %0.1f s", cycle, plant_s);
    $display("printer: position X %0.3f Y %0.3f Z %0.3f mm, E %0.3f mm", x_mm, y_mm, z_mm, e_mm);
    $display("printer: temperatures hot end %0.1f, bed %0.1f, chamber %0.1f C", t_hot, t_bed, t_ch);
    $display("printer: crashes %0d, stalls %0d, steps while disabled %0d, skipped %0d, cold extrusion %0d",
             crashes, stalls, ignored_steps, skipped, cold_extrude);
    $display("printer: thermocouple reads %0d and %0d, SPI timing errors %0d",
             tc_reads[0], tc_reads[1], spi_errs);
    if (trace_fd != 0) $fclose(trace_fd);
  end

endmodule

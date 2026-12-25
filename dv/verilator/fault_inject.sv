// Single-bit fault injector for the fault-injection campaign
// (util/fault_campaign.py). Simulation only, in the sim_fi target.
//
// Plusargs:
//   +fi_target=N  0 none (golden run), 1 register file, 2 decoded instruction
//                 register (ID stage), 3 PC of the ID stage, 4 data RAM word
//                 (where the workload's arrays are; three banks of 4K words),
//                 5 instruction RAM word (code and constants, such as the
//                 inspection networks' weights)
//   +fi_cycle=C   clock cycle after reset at which to flip the bit
//   +fi_index=I   register number (1-31), or data or instruction RAM word index
//   +fi_bit=B     bit to flip (0-31)
//
// The flip lands on the falling clock edge, between two rising edges, as a
// particle strike would: the flop keeps the wrong value until it next loads.
// Flipping on the rising edge instead races the target's own update, and
// whichever block Verilator runs last wins, so a flip can vanish if the flop
// loads on that edge; the outcome then depends on the build. It prints one
// line, so the campaign log shows what was hit.
module fault_inject #(
  parameter int unsigned HardenConfig = 0
) (
  input logic clk_i,
  input logic rst_ni
);

  int unsigned fi_target = 0, fi_cycle = 0, fi_index = 0, fi_bit = 0;
  int unsigned cyc = 0;

  initial begin
    void'($value$plusargs("fi_target=%d", fi_target));
    void'($value$plusargs("fi_cycle=%d", fi_cycle));
    void'($value$plusargs("fi_index=%d", fi_index));
    void'($value$plusargs("fi_bit=%d", fi_bit));
  end

  logic fire;
  assign fire = fi_target != 0 && rst_ni && cyc == fi_cycle;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) cyc <= 0;
    else         cyc <= cyc + 1;
  end

  logic [4:0] bit_sel;
  assign bit_sel = fi_bit[4:0];

  // The register file is 39 bits wide with ECC; only data bits 0-31 are hit.
  /* verilator lint_off WIDTH */
  for (genvar i = 1; i < 32; i++) begin : g_rf
    always @(negedge clk_i) begin
      if (fire && fi_target == 1 && fi_index == i) begin
        top_verilator.u_ibex_demo_system.u_top.gen_regfile_ff.register_file_i.g_rf_flops[i].rf_reg_q[bit_sel] <=
          ~top_verilator.u_ibex_demo_system.u_top.gen_regfile_ff.register_file_i.g_rf_flops[i].rf_reg_q[bit_sel];
      end
    end
  end

  always @(negedge clk_i) begin
    if (fire) begin
      $display("FI: flip target %0d index %0d bit %0d at cycle %0d", fi_target, fi_index, fi_bit, cyc);
      case (fi_target)
        2: top_verilator.u_ibex_demo_system.u_top.u_ibex_core.if_stage_i.instr_rdata_id_o[bit_sel] <=
             ~top_verilator.u_ibex_demo_system.u_top.u_ibex_core.if_stage_i.instr_rdata_id_o[bit_sel];
        3: top_verilator.u_ibex_demo_system.u_top.u_ibex_core.if_stage_i.pc_id_o[bit_sel] <=
             ~top_verilator.u_ibex_demo_system.u_top.u_ibex_core.if_stage_i.pc_id_o[bit_sel];
        4: case (fi_index / 4096)
             0: top_verilator.u_ibex_demo_system.u_dram.u_ram.gen_banked.g_bank[0].u_impl_generic.mem[fi_index % 4096][bit_sel] <=
                  ~top_verilator.u_ibex_demo_system.u_dram.u_ram.gen_banked.g_bank[0].u_impl_generic.mem[fi_index % 4096][bit_sel];
             1: top_verilator.u_ibex_demo_system.u_dram.u_ram.gen_banked.g_bank[1].u_impl_generic.mem[fi_index % 4096][bit_sel] <=
                  ~top_verilator.u_ibex_demo_system.u_dram.u_ram.gen_banked.g_bank[1].u_impl_generic.mem[fi_index % 4096][bit_sel];
             2: top_verilator.u_ibex_demo_system.u_dram.u_ram.gen_banked.g_bank[2].u_impl_generic.mem[fi_index % 4096][bit_sel] <=
                  ~top_verilator.u_ibex_demo_system.u_dram.u_ram.gen_banked.g_bank[2].u_impl_generic.mem[fi_index % 4096][bit_sel];
             default: ;
           endcase
        5: top_verilator.u_ibex_demo_system.u_ram.u_ram.gen_generic.u_impl_generic.mem[fi_index][bit_sel] <=
             ~top_verilator.u_ibex_demo_system.u_ram.u_ram.gen_generic.u_impl_generic.mem[fi_index][bit_sel];
        default: ;
      endcase
    end
  end
  /* verilator lint_on WIDTH */

  // Report alerts and SoC resets as they happen (the first few of each).
  logic alert_q = 1'b0, srst_q = 1'b1;
  int unsigned alerts_seen = 0, resets_seen = 0;
  always @(posedge clk_i) begin
    alert_q <= top_verilator.u_ibex_demo_system.alert_major_internal |
               top_verilator.u_ibex_demo_system.alert_major_bus;
    srst_q  <= top_verilator.u_ibex_demo_system.syswdt_rst_n;
    if (cyc > 2 && !alert_q && (top_verilator.u_ibex_demo_system.alert_major_internal |
                     top_verilator.u_ibex_demo_system.alert_major_bus) && alerts_seen < 3) begin
      $display("FI: major alert at cycle %0d (internal %0d, bus %0d)", cyc,
               top_verilator.u_ibex_demo_system.alert_major_internal,
               top_verilator.u_ibex_demo_system.alert_major_bus);
      alerts_seen <= alerts_seen + 1;
    end
    if (cyc > 2 && srst_q && !top_verilator.u_ibex_demo_system.syswdt_rst_n && resets_seen < 3) begin
      $display("FI: system watchdog reset at cycle %0d", cyc);
      resets_seen <= resets_seen + 1;
    end
  end

  // The cycle count at the end of the run, for picking injection times.
  final $display("FI: cycles %0d", cyc);

  if (HardenConfig > 4) begin : g_bad_config
    $error("HardenConfig must be 0-4");
  end

endmodule

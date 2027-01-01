// Fault injector for the fault-injection campaign (util/fault_campaign.py).
// Simulation only, in the sim_fi and sim_fi_printer targets.
//
// Plusargs:
//   +fi_target=N  0 none (golden run), 1 register file, 2 decoded instruction
//                 register (ID stage), 3 PC of the ID stage, 4 data RAM word
//                 (where the workload's arrays are; three banks of 4K words),
//                 5 instruction RAM word (code and constants, such as the
//                 inspection networks' weights), 6 other core flip-flops,
//                 7 peripheral state (see below)
//   +fi_cycle=C   clock cycle after reset at which to flip the bit
//   +fi_index=I   register number (1-31), data or instruction RAM word index,
//                 or for targets 6 and 7 the register in the lists below
//   +fi_bit=B     bit to flip (0-31; taken modulo the register's width)
//   +fi_width=W   flip W adjacent bits, B to B+W-1, in the same word: a
//                 multiple-bit upset (default 1; RAM words wrap within their
//                 32 data bits, registers within their width)
//
// Target 6, core 0's flip-flops outside the register file and the ID stage:
//   0 controller state     1 load-store unit state  2 last data address
//   3 multiply/divide state 4 divider numerator     5 prefetch fetch address
//   6 mstatus  7 mepc  8 mtvec  9 mcause
// Target 7, the voted peripheral state (one copy of the three in C2 and up;
// the single register in C0 and C1):
//   0 motion axis A  1 motion axis B  2 motion run/enable/CoreXY
//   3 motion CoreXY endstop limits  4-6 PWM channels 12-14 (the heaters)
//   7 heater watchdog  8 thermal interlock, global  9 thermal interlock,
//   hot-end channel  10 system watchdog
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

  int unsigned fi_target = 0, fi_cycle = 0, fi_index = 0, fi_bit = 0, fi_width = 1;
  int unsigned cyc = 0;

  initial begin
    void'($value$plusargs("fi_target=%d", fi_target));
    void'($value$plusargs("fi_cycle=%d", fi_cycle));
    void'($value$plusargs("fi_index=%d", fi_index));
    void'($value$plusargs("fi_bit=%d", fi_bit));
    void'($value$plusargs("fi_width=%d", fi_width));
    if (fi_width < 1) fi_width = 1;
  end

  logic fire;
  logic [31:0] fi_mask32;   // the bits flipped in a 32-bit target
  always_comb begin
    fi_mask32 = '0;
    for (int w = 0; w < 32; w++)
      if (w < fi_width) fi_mask32[(fi_bit + w) % 32] = 1'b1;
  end
  assign fire = fi_target != 0 && rst_ni && cyc == fi_cycle;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) cyc <= 0;
    else         cyc <= cyc + 1;
  end

  // The register file is 39 bits wide with ECC; only data bits 0-31 are hit.
  /* verilator lint_off WIDTH */
  for (genvar i = 1; i < 32; i++) begin : g_rf
    always @(negedge clk_i) begin
      if (fire && fi_target == 1 && fi_index == i) begin
        for (int w = 0; w < fi_width; w++) begin
          top_verilator.u_ibex_demo_system.u_top.gen_regfile_ff.register_file_i.g_rf_flops[i].rf_reg_q[(fi_bit + w) % 32] <=
            ~top_verilator.u_ibex_demo_system.u_top.gen_regfile_ff.register_file_i.g_rf_flops[i].rf_reg_q[(fi_bit + w) % 32];
        end
      end
    end
  end

`define FI_FLIP(P) \
    for (int w = 0; w < fi_width; w++) P[(fi_bit + w) % $bits(P)] <= ~P[(fi_bit + w) % $bits(P)];
// 32-bit targets, RAM words among them, take one masked assignment: Verilator
// does not support a delayed assignment to an array element inside a loop.
`define FI_FLIP32(P) P <= P ^ fi_mask32;
`define CORE top_verilator.u_ibex_demo_system.u_top.u_ibex_core
`define SOC top_verilator.u_ibex_demo_system

  always @(negedge clk_i) begin
    if (fire) begin
      $display("FI: flip target %0d index %0d bit %0d width %0d at cycle %0d", fi_target, fi_index,
               fi_bit, fi_width, cyc);
      case (fi_target)
        2: `FI_FLIP32(`CORE.if_stage_i.instr_rdata_id_o)
        3: `FI_FLIP32(`CORE.if_stage_i.pc_id_o)
        4: case (fi_index / 4096)
             0: `FI_FLIP32(`SOC.u_dram.u_ram.gen_banked.g_bank[0].u_impl_generic.mem[fi_index % 4096])
             1: `FI_FLIP32(`SOC.u_dram.u_ram.gen_banked.g_bank[1].u_impl_generic.mem[fi_index % 4096])
             2: `FI_FLIP32(`SOC.u_dram.u_ram.gen_banked.g_bank[2].u_impl_generic.mem[fi_index % 4096])
             default: ;
           endcase
        5: `FI_FLIP32(`SOC.u_ram.u_ram.gen_generic.u_impl_generic.mem[fi_index])
        6: case (fi_index)
             0: `FI_FLIP(`CORE.id_stage_i.controller_i.ctrl_fsm_cs)
             1: `FI_FLIP(`CORE.load_store_unit_i.ls_fsm_cs)
             2: `FI_FLIP(`CORE.load_store_unit_i.addr_last_q)
             3: `FI_FLIP(`CORE.ex_block_i.gen_multdiv_fast.multdiv_i.md_state_q)
             4: `FI_FLIP(`CORE.ex_block_i.gen_multdiv_fast.multdiv_i.op_numerator_q)
             5: `FI_FLIP(`CORE.if_stage_i.gen_prefetch_buffer.prefetch_buffer_i.fetch_addr_q)
             6: `FI_FLIP(`CORE.cs_registers_i.u_mstatus_csr.rdata_q)
             7: `FI_FLIP(`CORE.cs_registers_i.u_mepc_csr.rdata_q)
             8: `FI_FLIP(`CORE.cs_registers_i.u_mtvec_csr.rdata_q)
             9: `FI_FLIP(`CORE.cs_registers_i.u_mcause_csr.rdata_q)
             default: ;
           endcase
        default: ;
      endcase
    end
  end

  // Target 7: the state register of a peripheral, copy 0 when it is voted.
  // PERIPH names the motion and PWM registers, SAFETY those of the safety
  // blocks, as PeriphTmr and SafetyTmr in ibex_demo_system.sv (C4SafetyTmr
  // at its default).
  if (HardenConfig == 2 || HardenConfig == 3) begin : g_periph_tmr
`define PERIPH(P) P.g_tmr.q0
`define SAFETY(P) P.g_tmr.q0
`include "fault_inject_periph.svh"
`undef PERIPH
`undef SAFETY
  end else if (HardenConfig == 4) begin : g_periph_safety
`define PERIPH(P) P.g_plain.q
`define SAFETY(P) P.g_tmr.q0
`include "fault_inject_periph.svh"
`undef PERIPH
`undef SAFETY
  end else begin : g_periph_plain
`define PERIPH(P) P.g_plain.q
`define SAFETY(P) P.g_plain.q
`include "fault_inject_periph.svh"
`undef PERIPH
`undef SAFETY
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

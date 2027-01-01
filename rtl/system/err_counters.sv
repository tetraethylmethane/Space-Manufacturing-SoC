// Error counters at soc_pkg::FDIR_BASE.
//
// Counts the fault events of the SoC, one counter each, so firmware can
// report them (the `E` telemetry record) and the fault-injection campaign can
// read what was detected. An event is counted on each rising edge of its
// input, so an input that stays high counts once.
//
// It sits on the power-on reset, not the SoC reset, so the counts survive a
// reset by the system watchdog.
//
// Event inputs in the SoC (ibex_demo_system.sv):
//   0 Ibex minor alert            4 heater watchdog expiry
//   1 Ibex major alert (internal) 5 thermal interlock trip
//   2 Ibex major alert (bus)      6 system watchdog reset
//   3 bus error response          7 ECC correction, instruction RAM
//   8 ECC uncorrectable, instr. RAM 9 TMR core outvoted
//  10 program reloaded           11 SEM correction (configuration memory)
//  12 SEM uncorrectable error    13 ECC correction, data RAM
//  14 ECC uncorrectable, data RAM 15 peripheral vote mismatch (C2, C3; C4 safety blocks)
//
// Registers, 32-bit accesses:
//   +0x00 + 4n COUNT_n r  events on input n, saturating at 2^CountWidth - 1
//   +0x40 LEVEL        r  current level of each input
//   +0x44 SEEN         r  inputs counted since the last clear
//   +0x48 CLEAR        w  write Key to zero every count and SEEN; other
//                         values are ignored
//   +0x4C CONFIG       r  the SoC's hardening configuration (HardenConfig)
// Other offsets read as 0 and ignore writes.
module err_counters #(
  parameter int unsigned Events    = 8,
  parameter int unsigned CountWidth = 32,
  parameter logic [31:0] Config    = 0,
  parameter logic [31:0] Key       = 32'h5AFE_C0DE,
  parameter int unsigned AddrWidth = 32,
  parameter int unsigned DataWidth = 32,
  parameter int unsigned RegAddr   = 12
) (
  input  logic clk_i,
  input  logic rst_ni,   // power-on reset only

  input  logic                 device_req_i,
  input  logic [AddrWidth-1:0] device_addr_i,
  input  logic                 device_we_i,
  input  logic [3:0]           device_be_i,
  input  logic [DataWidth-1:0] device_wdata_i,
  output logic                 device_rvalid_o,
  output logic [DataWidth-1:0] device_rdata_o,

  input  logic [Events-1:0] event_i
);

  localparam logic [RegAddr-1:0] LevelReg = RegAddr'('h40);
  localparam logic [RegAddr-1:0] SeenReg  = RegAddr'('h44);
  localparam logic [RegAddr-1:0] ClearReg = RegAddr'('h48);
  localparam logic [RegAddr-1:0] ConfigReg = RegAddr'('h4C);

  logic [RegAddr-1:0] reg_addr;
  logic               rd, clear;
  assign reg_addr = device_addr_i[RegAddr-1:0];
  assign rd       = device_req_i && !device_we_i;
  assign clear    = device_req_i && device_we_i && reg_addr == ClearReg &&
                    device_wdata_i == Key;

  logic [Events-1:0] prev_q, seen_q, rise;
  logic [CountWidth-1:0] count_q [Events];
  assign rise = event_i & ~prev_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      prev_q <= '0;
      seen_q <= '0;
      for (int n = 0; n < Events; n++) count_q[n] <= '0;
    end else begin
      prev_q <= event_i;
      // An event in the same clock as a clear is counted after it.
      if (clear) seen_q <= rise;
      else       seen_q <= seen_q | rise;
      for (int n = 0; n < Events; n++) begin
        if (clear)                            count_q[n] <= CountWidth'(rise[n]);
        else if (rise[n] && count_q[n] != '1) count_q[n] <= count_q[n] + 1'b1;
      end
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      device_rvalid_o <= 1'b0;
      device_rdata_o  <= '0;
    end else begin
      device_rvalid_o <= device_req_i;
      device_rdata_o  <= '0;
      if (rd) begin
        if (reg_addr == LevelReg)     device_rdata_o <= 32'(event_i);
        else if (reg_addr == SeenReg) device_rdata_o <= 32'(seen_q);
        else if (reg_addr == ConfigReg) device_rdata_o <= Config;
        else begin
          for (int n = 0; n < Events; n++) begin
            if (reg_addr == RegAddr'(4 * n)) device_rdata_o <= 32'(count_q[n]);
          end
        end
      end
    end
  end

  logic [AddrWidth-1-RegAddr:0] unused_device_addr;
  logic [3:0]                   unused_be;
  assign unused_device_addr = device_addr_i[AddrWidth-1:RegAddr];
  assign unused_be          = device_be_i;

endmodule

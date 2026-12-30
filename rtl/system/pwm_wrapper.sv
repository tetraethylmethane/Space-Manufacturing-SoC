// Copyright lowRISC contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// This wrapper instantiates a series of PWMs and distributes requests from the device bus.
//
// Channel n: pulse width at +8n, counter maximum at +8n+4 (period max+1 ticks),
// prescaler at +0x400+4n (one tick every prescale+1 clocks; reset 0). PWM
// frequency = clock / ((prescale+1) * (max+1)): about 195 kHz at the reset
// values, down to about 3 Hz for heaters switched by relays. Write-only.
//
// With Tmr set, every channel's registers and counters are held in tmr_reg
// (three copies, voted, rewritten every clock), and tmr_err_o is high while
// any copies disagree.
module pwm_wrapper #(
  parameter int PwmWidth     = 12,
  parameter int PwmCtrSize   = 8,
  parameter int BusAddrWidth = 32,
  parameter int BusDataWidth = 32,
  parameter bit Tmr          = 1'b0
) (
  input  logic clk_i,
  input  logic rst_ni,

  // IO for device bus.
  input  logic                    device_req_i,
  input  logic [BusAddrWidth-1:0] device_addr_i,
  input  logic                    device_we_i,
  input  logic [3:0]              device_be_i,
  input  logic [BusDataWidth-1:0] device_wdata_i,
  output logic                    device_rvalid_o,
  output logic [BusDataWidth-1:0] device_rdata_o,

  // Collected output of all PWMs.
  output logic [PwmWidth-1:0] pwm_o,
  output logic                tmr_err_o
);

  logic [PwmWidth-1:0] chan_err;
  assign tmr_err_o = |chan_err;

  localparam int unsigned AddrWidth = 10;

  // Bits 11:10 select the block: 0 width and maximum, 1 prescalers.
  logic sel_ctr, sel_pre;
  assign sel_ctr = device_addr_i[11:10] == 2'b00;
  assign sel_pre = device_addr_i[11:10] == 2'b01;
  localparam int unsigned PwmIdxOffset = $clog2(BusAddrWidth / 8) + 1;
  localparam int unsigned PwmIdxWidth = AddrWidth - PwmIdxOffset;

  // Generate PwmWidth number of PWMs.
  for (genvar i = 0; i < PwmWidth; i++) begin : gen_pwm
    logic [PwmCtrSize-1:0] data_d;
    logic [PwmCtrSize-1:0] counter_q;
    logic [PwmCtrSize-1:0] pulse_width_q;
    logic counter_en;
    logic pulse_width_en;
    logic [PwmIdxWidth-1:0] pwm_idx;
    logic [15:0] prescale_q, tick_cnt_q;
    logic        prescale_en, tick;

    assign pwm_idx = i;

    // Byte enables are currently unsupported for PWM.
    assign data_d         = device_wdata_i[PwmCtrSize-1:0]; // Only take PwmCtrSize LSBs.
    // Each PWM has a 64-bit block. The most significant 32 bits are the counter and the least
    // significant 32 bits are the pulse width.
    assign counter_en     = device_req_i & device_we_i & sel_ctr
                                         & (device_addr_i[AddrWidth-1:PwmIdxOffset] == pwm_idx)
                                         & device_addr_i[PwmIdxOffset-1];
    assign pulse_width_en = device_req_i & device_we_i & sel_ctr
                                         & (device_addr_i[AddrWidth-1:PwmIdxOffset] == pwm_idx)
                                         & ~device_addr_i[PwmIdxOffset-1];

    // Prescaler: one tick every prescale_q + 1 clocks.
    assign prescale_en = device_req_i & device_we_i & sel_pre
                         & (device_addr_i[AddrWidth-1:2] == (AddrWidth-2)'(i));
    assign tick        = (tick_cnt_q == '0);

    logic [PwmCtrSize-1:0] counter_d, pulse_width_d;
    logic [15:0]           prescale_d, tick_cnt_d;
    logic                  reg_err, pwm_err;

    always_comb begin
      counter_d     = counter_en     ? data_d : counter_q;
      pulse_width_d = pulse_width_en ? data_d : pulse_width_q;
      prescale_d    = prescale_en ? device_wdata_i[15:0] : prescale_q;
      tick_cnt_d    = tick ? prescale_q : tick_cnt_q - 16'd1;
    end

    tmr_reg #(
      .Width     (2 * PwmCtrSize + 32),
      .ResetValue('0),
      .Enable    (Tmr)
    ) u_regs (
      .clk_i (clk_i),
      .rst_ni(rst_ni),
      .d_i   ({counter_d, pulse_width_d, prescale_d, tick_cnt_d}),
      .q_o   ({counter_q, pulse_width_q, prescale_q, tick_cnt_q}),
      .err_o (reg_err)
    );
    assign chan_err[i] = reg_err | pwm_err;

    pwm #(
      .CtrSize( PwmCtrSize ),
      .Tmr    ( Tmr        )
    ) u_pwm (
      .clk_i        (clk_i),
      .rst_ni       (rst_ni),
      .pulse_width_i(pulse_width_q),
      .max_counter_i(counter_q),
      .tick_i       (tick),
      .modulated_o  (pwm_o[i]),
      .tmr_err_o    (pwm_err)
    );
  end : gen_pwm

  // Generating the device bus output.
  // Reading from PWM currently not possible.
  assign device_rdata_o = 32'b0;
  always @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      device_rvalid_o <= 1'b0;
    end else begin
      // TODO only set rvalid if rdata was valid.
      device_rvalid_o <= device_req_i;
    end
  end

  logic _unused;
  assign _unused = ^device_be_i ^ ^device_wdata_i;
endmodule

// Copyright lowRISC contributors.
// Licensed under the Apache License, Version 2.0, see LICENSE for details.
// SPDX-License-Identifier: Apache-2.0

// With Tmr set, the counter and the output flop are held in tmr_reg (three
// copies, voted, rewritten every clock), and tmr_err_o is high while the
// copies disagree.
module pwm #(
  parameter int CtrSize = 8,
  parameter bit Tmr     = 1'b0
) (
  input  logic clk_i,
  input  logic rst_ni,

  // To produce an always-on signal, you will need to make pulse_width_i > max_counter_i.
  input  logic [CtrSize-1:0] pulse_width_i,
  input  logic [CtrSize-1:0] max_counter_i,
  // The counter advances only on clocks with tick_i set (the prescaler).
  input  logic               tick_i,

  output logic modulated_o,
  output logic tmr_err_o
);
  logic [CtrSize-1:0] counter, counter_d;
  logic               modulated_d;

  always_comb begin
    counter_d   = counter;
    modulated_d = modulated_o;
    if (max_counter_i == 0) begin
      // Set output to low when maximum is zero.
      counter_d   = '0;
      modulated_d = 1'b0;
    end else begin
      // Wrap the counter once it gets to the maximum.
      if (tick_i) begin
        if (counter < max_counter_i) begin
          counter_d = counter + 1;
        end else begin
          counter_d = 0;
        end
      end
      // Set output to high for pulse_width_i/max_counter_i amount of time.
      modulated_d = pulse_width_i > counter;
    end
  end

  tmr_reg #(
    .Width     (CtrSize + 1),
    .ResetValue('0),
    .Enable    (Tmr)
  ) u_state (
    .clk_i (clk_i),
    .rst_ni(rst_ni),
    .d_i   ({counter_d, modulated_d}),
    .q_o   ({counter, modulated_o}),
    .err_o (tmr_err_o)
  );
endmodule

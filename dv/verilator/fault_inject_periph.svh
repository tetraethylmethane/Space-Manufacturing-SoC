// Target 7 of fault_inject.sv, included once per kind of configuration
// with PERIPH(P) (motion and PWM) and SAFETY(P) (heater watchdog, thermal
// interlock, system watchdog) naming the register inside tmr_reg instance P:
// copy 0 of three when that state is voted, the single register otherwise.
always @(negedge clk_i) begin
  if (fire && fi_target == 7) begin
    case (fi_index)
      0:  `FI_FLIP(`PERIPH(`SOC.u_motion.g_axis[0].u_state))
      1:  `FI_FLIP(`PERIPH(`SOC.u_motion.g_axis[1].u_state))
      2:  `FI_FLIP(`PERIPH(`SOC.u_motion.u_glob))
      3:  `FI_FLIP(`PERIPH(`SOC.u_motion.u_xy))
`ifdef PRINTER_SIL
      // the hot end, bed and chamber heaters
      4:  `FI_FLIP(`PERIPH(`SOC.u_pwm.gen_pwm[12].u_regs))
      5:  `FI_FLIP(`PERIPH(`SOC.u_pwm.gen_pwm[13].u_regs))
      6:  `FI_FLIP(`PERIPH(`SOC.u_pwm.gen_pwm[14].u_regs))
`else
      // 12 channels without the printer model; 11 is the heater channel
      4:  `FI_FLIP(`PERIPH(`SOC.u_pwm.gen_pwm[0].u_regs))
      5:  `FI_FLIP(`PERIPH(`SOC.u_pwm.gen_pwm[5].u_regs))
      6:  `FI_FLIP(`PERIPH(`SOC.u_pwm.gen_pwm[11].u_regs))
`endif
      7:  `FI_FLIP(`SAFETY(`SOC.u_wdog.u_state))
      8:  `FI_FLIP(`SAFETY(`SOC.u_tguard.u_glob))
      9:  `FI_FLIP(`SAFETY(`SOC.u_tguard.g_chan[2].u_chan))
      10: `FI_FLIP(`SAFETY(`SOC.u_syswdt.u_state))
      default: ;
    endcase
  end
end

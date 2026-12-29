; Set-point step job (printer_step_sil): the hot end heats to 220 C, then is
; lowered to 200 C and held there for two settling windows. The check
; (util/run_printer_step.sh) is that lowering the set point raises no fault and
; the temperature does not dip below the new set point.
M109 S220
M109 S200
M109 S200

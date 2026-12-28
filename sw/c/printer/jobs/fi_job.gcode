; Fault-injection job (printer_fi): one layer of the simulation job's square,
; with the model started hot (+printer_t0_hot=200 +printer_t0_bed=60
; +printer_t0_chamber=35): homing, the heaters settling, one layer and its
; inspection, about 30 M cycles (util/run_printer_fi.sh).
G28
M141 S35
M140 S60
M104 S200
M190 S60
M109 S200
G90
G92 E0
G1 Z0.2 F600
G0 X60 Y40 F6000
;LAYER:0
G1 X66 Y40 E0.2 F1800
G1 X66 Y46 E0.4
G1 X60 Y46 E0.6
G1 X60 Y40 E0.8
;END
M104 S0
M140 S0
M141 S0
M84

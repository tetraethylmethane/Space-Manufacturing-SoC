; Multi-layer fault-injection job (printer_fi4): the four layers of the
; simulation job's square (jobs/sil_job.gcode), with the model started hot
; (+printer_t0_hot=200 +printer_t0_bed=60 +printer_t0_chamber=35): homing,
; the heaters settling, four layers, each inspected at its layer change. For
; the campaign over whole jobs (util/run_printer_fi.sh with JOB=fi4).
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
;LAYER:1
G1 Z0.4 F600
G1 X66 Y40 E1.0 F1800
G1 X66 Y46 E1.2
G1 X60 Y46 E1.4
G1 X60 Y40 E1.6
;LAYER:2
G1 Z0.6 F600
G1 X66 Y40 E1.8 F1800
G1 X66 Y46 E2.0
G1 X60 Y46 E2.2
G1 X60 Y40 E2.4
;LAYER:3
G1 Z0.8 F600
G1 X66 Y40 E2.6 F1800
G1 X66 Y46 E2.8
G1 X60 Y46 E3.0
G1 X60 Y40 E3.2
;END
M104 S0
M140 S0
M141 S0
M84

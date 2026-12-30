; Motor bench test sequence (printer_motor_sil), shortened for the simulation.
; The full test (doc/test-plan-motor-vacuum.md) is driven from the host by
; util/motor_vacuum_test.py with the same structure: home everything once,
; home X a few times for the endstop's repeatability, run moves like a print,
; home X to see whether steps were lost, run moves at the firmware's maximum
; feed and acceleration, and home X again. Only X moves: on the rig the Y and
; Z endstop inputs are held triggered (+printer_rig in the model).
; util/run_printer_motor.sh checks that every homing after the first finds
; the endstop within one step of where the firmware expected it (H records).
M104 S0
M140 S0
G28
G90
; Repeatability: four homings of X, the first dropped.
G1 X20 F3000
G28 X
G1 X20 F3000
G28 X
G1 X20 F3000
G28 X
G1 X20 F3000
G28 X
; Moves like a print.
G1 X35 F1800
G1 X12 F3000
G1 X50 F4800
G1 X8 F6000
G1 X41 F2400
G1 X17 F3600
G1 X29 F1800
G1 X5 F6000
G28 X
; Maximum feed and acceleration over the travel.
G1 X60 F6000
G1 X5
G1 X60
G1 X5
G1 X60
G1 X5
G28 X
M84

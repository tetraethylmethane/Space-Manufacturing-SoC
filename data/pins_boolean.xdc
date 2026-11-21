## Based on https://www.realdigital.org/downloads/8d5c167add28c014173edcf51db78bb9.txt
## and modified for Ibex

# clk input is from the 100 MHz oscillator on Boolean board
create_clock -add -name gclk -period 10.00 -waveform {0 5} [get_ports { IO_CLK }];
set_property -dict {PACKAGE_PIN F14 IOSTANDARD LVCMOS33} [get_ports {IO_CLK}]

# Set Bank 0 voltage
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]

# On-board Slide Switches
set_property -dict {PACKAGE_PIN V2 IOSTANDARD LVCMOS33} [get_ports {SW[0]}]
set_property -dict {PACKAGE_PIN U2 IOSTANDARD LVCMOS33} [get_ports {SW[1]}]
set_property -dict {PACKAGE_PIN U1 IOSTANDARD LVCMOS33} [get_ports {SW[2]}]
set_property -dict {PACKAGE_PIN T2 IOSTANDARD LVCMOS33} [get_ports {SW[3]}]
set_property -dict {PACKAGE_PIN T1 IOSTANDARD LVCMOS33} [get_ports {SW[4]}]
set_property -dict {PACKAGE_PIN R2 IOSTANDARD LVCMOS33} [get_ports {SW[5]}]
set_property -dict {PACKAGE_PIN R1 IOSTANDARD LVCMOS33} [get_ports {SW[6]}]
set_property -dict {PACKAGE_PIN P2 IOSTANDARD LVCMOS33} [get_ports {SW[7]}]
set_property -dict {PACKAGE_PIN P1 IOSTANDARD LVCMOS33} [get_ports {SW[8]}]
set_property -dict {PACKAGE_PIN N2 IOSTANDARD LVCMOS33} [get_ports {SW[9]}]
set_property -dict {PACKAGE_PIN N1 IOSTANDARD LVCMOS33} [get_ports {SW[10]}]
set_property -dict {PACKAGE_PIN M2 IOSTANDARD LVCMOS33} [get_ports {SW[11]}]
set_property -dict {PACKAGE_PIN M1 IOSTANDARD LVCMOS33} [get_ports {SW[12]}]
set_property -dict {PACKAGE_PIN L1 IOSTANDARD LVCMOS33} [get_ports {SW[13]}]
set_property -dict {PACKAGE_PIN K2 IOSTANDARD LVCMOS33} [get_ports {SW[14]}]
set_property -dict {PACKAGE_PIN K1 IOSTANDARD LVCMOS33} [get_ports {SW[15]}]

# On-board LEDs
set_property -dict {PACKAGE_PIN G1 IOSTANDARD LVCMOS33} [get_ports {LED[0]}]
set_property -dict {PACKAGE_PIN G2 IOSTANDARD LVCMOS33} [get_ports {LED[1]}]
set_property -dict {PACKAGE_PIN F1 IOSTANDARD LVCMOS33} [get_ports {LED[2]}]
set_property -dict {PACKAGE_PIN F2 IOSTANDARD LVCMOS33} [get_ports {LED[3]}]
set_property -dict {PACKAGE_PIN E1 IOSTANDARD LVCMOS33} [get_ports {LED[4]}]
set_property -dict {PACKAGE_PIN E2 IOSTANDARD LVCMOS33} [get_ports {LED[5]}]
set_property -dict {PACKAGE_PIN E3 IOSTANDARD LVCMOS33} [get_ports {LED[6]}]
set_property -dict {PACKAGE_PIN E5 IOSTANDARD LVCMOS33} [get_ports {LED[7]}]
set_property -dict {PACKAGE_PIN E6 IOSTANDARD LVCMOS33} [get_ports {LED[8]}]
set_property -dict {PACKAGE_PIN C3 IOSTANDARD LVCMOS33} [get_ports {LED[9]}]
set_property -dict {PACKAGE_PIN B2 IOSTANDARD LVCMOS33} [get_ports {LED[10]}]
set_property -dict {PACKAGE_PIN A2 IOSTANDARD LVCMOS33} [get_ports {LED[11]}]
set_property -dict {PACKAGE_PIN B3 IOSTANDARD LVCMOS33} [get_ports {LED[12]}]
set_property -dict {PACKAGE_PIN A3 IOSTANDARD LVCMOS33} [get_ports {LED[13]}]
set_property -dict {PACKAGE_PIN B4 IOSTANDARD LVCMOS33} [get_ports {LED[14]}]
set_property -dict {PACKAGE_PIN A4 IOSTANDARD LVCMOS33} [get_ports {LED[15]}]

# On-board Buttons
set_property -dict {PACKAGE_PIN J2 IOSTANDARD LVCMOS33} [get_ports {IO_RST}];   # Steak to be Reset. Was BTN[0]
set_property -dict {PACKAGE_PIN J5 IOSTANDARD LVCMOS33} [get_ports {BTN[1]}]
set_property -dict {PACKAGE_PIN H2 IOSTANDARD LVCMOS33} [get_ports {BTN[2]}]
set_property -dict {PACKAGE_PIN J1 IOSTANDARD LVCMOS33} [get_ports {BTN[3]}]

# On-board color LEDs
set_property -dict {PACKAGE_PIN V6 IOSTANDARD LVCMOS33} [get_ports {RGB_LED[0]}];   # RBG0_R
set_property -dict {PACKAGE_PIN V4 IOSTANDARD LVCMOS33} [get_ports {RGB_LED[1]}];   # RBG0_G
set_property -dict {PACKAGE_PIN U6 IOSTANDARD LVCMOS33} [get_ports {RGB_LED[2]}];   # RBG0_B
set_property -dict {PACKAGE_PIN U3 IOSTANDARD LVCMOS33} [get_ports {RGB_LED[3]}];   # RBG1_R
set_property -dict {PACKAGE_PIN V3 IOSTANDARD LVCMOS33} [get_ports {RGB_LED[4]}];   # RBG1_G
set_property -dict {PACKAGE_PIN V5 IOSTANDARD LVCMOS33} [get_ports {RGB_LED[5]}];   # RBG1_B

# UART
set_property -dict {PACKAGE_PIN V12 IOSTANDARD LVCMOS33} [get_ports {UART_RX}]
set_property -dict {PACKAGE_PIN U11 IOSTANDARD LVCMOS33} [get_ports {UART_TX}]

# Printer pins, from the pin plan in doc/chip-printer-spec.md (section 8).
# Header pin numbers are those of the 2x15 connectors J1 and J2 (schematic
# sheet 5): 1-4 and 10-13 on one row, 18-21 and 27-30 on the other, 7-9 and
# 22-24 the GPIO pins between them. FPGA pins from sheets 6, 11 and 12.

## J1 (bank 15, the only bank with XADC aux inputs)

# Analogue inputs, 0 to 1 V, unipolar: N goes to the sensor ground.
#   AIN0 bed NTC        VAUX0  JA1  header 1/2
#   AIN1 piezo          VAUX1  JB1  header 10/11
#   AIN2 pressure       VAUX2  JB2  header 12/13
#   AIN3 chamber NTC    VAUX8  JA2  header 3/4
#   AIN4 MQ-135         VAUX9  JA3  header 30/29
set_property -dict {PACKAGE_PIN B13 IOSTANDARD LVCMOS33} [get_ports {AIN_P[0]}]
set_property -dict {PACKAGE_PIN A13 IOSTANDARD LVCMOS33} [get_ports {AIN_N[0]}]
set_property -dict {PACKAGE_PIN B15 IOSTANDARD LVCMOS33} [get_ports {AIN_P[1]}]
set_property -dict {PACKAGE_PIN A15 IOSTANDARD LVCMOS33} [get_ports {AIN_N[1]}]
set_property -dict {PACKAGE_PIN B17 IOSTANDARD LVCMOS33} [get_ports {AIN_P[2]}]
set_property -dict {PACKAGE_PIN A17 IOSTANDARD LVCMOS33} [get_ports {AIN_N[2]}]
set_property -dict {PACKAGE_PIN B14 IOSTANDARD LVCMOS33} [get_ports {AIN_P[3]}]
set_property -dict {PACKAGE_PIN A14 IOSTANDARD LVCMOS33} [get_ports {AIN_N[3]}]
set_property -dict {PACKAGE_PIN E12 IOSTANDARD LVCMOS33} [get_ports {AIN_P[4]}]
set_property -dict {PACKAGE_PIN D12 IOSTANDARD LVCMOS33} [get_ports {AIN_N[4]}]

# SPI on the GPIO pins between PMODA and PMODB: SCK 7, MOSI 8, MISO 9,
# CS0 22, CS1 23. Jumper header pins 8 and 9 for the loopback test. MISO is
# pulled up, so an open pin reads 0xFF.
set_property -dict {PACKAGE_PIN C18 IOSTANDARD LVCMOS33} [get_ports {SPI_SCK}]
set_property -dict {PACKAGE_PIN E18 IOSTANDARD LVCMOS33} [get_ports {SPI_MOSI}]
set_property -dict {PACKAGE_PIN G18 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {SPI_MISO}]
set_property -dict {PACKAGE_PIN H18 IOSTANDARD LVCMOS33} [get_ports {SPI_CS_N[0]}]
set_property -dict {PACKAGE_PIN F18 IOSTANDARD LVCMOS33} [get_ports {SPI_CS_N[1]}]

# I2C on JA4, header 28 (SCL) and 27 (SDA). The internal pull-ups are weak;
# fit 4.7k pull-ups to 3.3 V when a real device is connected.
set_property -dict {PACKAGE_PIN C13 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {I2C_SCL}]
set_property -dict {PACKAGE_PIN C14 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {I2C_SDA}]

# HX711 load-cell amplifier on JB3: SCK header 21, DOUT header 20.
set_property -dict {PACKAGE_PIN B16 IOSTANDARD LVCMOS33} [get_ports {HX711_SCK}]
set_property -dict {PACKAGE_PIN A16 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {HX711_DOUT}]

# Endstops X (header 19), Y (18), Z (GPIO, header 24); pulled up, so a switch
# to ground reads low.
set_property -dict {PACKAGE_PIN C17 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {ENDSTOP[0]}]
set_property -dict {PACKAGE_PIN B18 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {ENDSTOP[1]}]
set_property -dict {PACKAGE_PIN D18 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {ENDSTOP[2]}]

## J2 (bank 34)

# Stepper STEP/DIR on PMODD: A header 10/11, B 12/13, Z 21/20, E 19/18.
set_property -dict {PACKAGE_PIN R4 IOSTANDARD LVCMOS33} [get_ports {MOTION_STEP[0]}]
set_property -dict {PACKAGE_PIN T3 IOSTANDARD LVCMOS33} [get_ports {MOTION_DIR[0]}]
set_property -dict {PACKAGE_PIN N5 IOSTANDARD LVCMOS33} [get_ports {MOTION_STEP[1]}]
set_property -dict {PACKAGE_PIN N4 IOSTANDARD LVCMOS33} [get_ports {MOTION_DIR[1]}]
set_property -dict {PACKAGE_PIN L5 IOSTANDARD LVCMOS33} [get_ports {MOTION_STEP[2]}]
set_property -dict {PACKAGE_PIN M4 IOSTANDARD LVCMOS33} [get_ports {MOTION_DIR[2]}]
set_property -dict {PACKAGE_PIN K4 IOSTANDARD LVCMOS33} [get_ports {MOTION_STEP[3]}]
set_property -dict {PACKAGE_PIN L4 IOSTANDARD LVCMOS33} [get_ports {MOTION_DIR[3]}]
# Shared driver enable, active low, GPIO header 23.
set_property -dict {PACKAGE_PIN K3 IOSTANDARD LVCMOS33} [get_ports {MOTION_EN_N}]

# OV7670 camera: D0-D7 on PMODC, PCLK/HREF/VSYNC/XCLK on JCD_0-3. PCLK is
# sampled by the system clock, so it needs no clock-capable pin. Spare: M3.
set_property -dict {PACKAGE_PIN T6 IOSTANDARD LVCMOS33} [get_ports {CAM_D[0]}]
set_property -dict {PACKAGE_PIN T5 IOSTANDARD LVCMOS33} [get_ports {CAM_D[1]}]
set_property -dict {PACKAGE_PIN R5 IOSTANDARD LVCMOS33} [get_ports {CAM_D[2]}]
set_property -dict {PACKAGE_PIN T4 IOSTANDARD LVCMOS33} [get_ports {CAM_D[3]}]
set_property -dict {PACKAGE_PIN R7 IOSTANDARD LVCMOS33} [get_ports {CAM_D[4]}]
set_property -dict {PACKAGE_PIN R6 IOSTANDARD LVCMOS33} [get_ports {CAM_D[5]}]
set_property -dict {PACKAGE_PIN P6 IOSTANDARD LVCMOS33} [get_ports {CAM_D[6]}]
set_property -dict {PACKAGE_PIN P5 IOSTANDARD LVCMOS33} [get_ports {CAM_D[7]}]
# Pull-downs keep VSYNC, HREF and PCLK idle when no camera is fitted.
set_property -dict {PACKAGE_PIN M5 IOSTANDARD LVCMOS33 PULLDOWN TRUE} [get_ports {CAM_PCLK}]
set_property -dict {PACKAGE_PIN L6 IOSTANDARD LVCMOS33 PULLDOWN TRUE} [get_ports {CAM_HREF}]
set_property -dict {PACKAGE_PIN K6 IOSTANDARD LVCMOS33 PULLDOWN TRUE} [get_ports {CAM_VSYNC}]
set_property -dict {PACKAGE_PIN J6 IOSTANDARD LVCMOS33} [get_ports {CAM_XCLK}]

## Servo headers J4-J7 (bank 14): signal through 510 ohm, plus GND. Leave VS
## unconnected.
# Hot end J4, bed J5, chamber walls J6, camera LED ring J7 (PWM channels 12-15).
set_property -dict {PACKAGE_PIN M14 IOSTANDARD LVCMOS33} [get_ports {HEATER[0]}]
set_property -dict {PACKAGE_PIN M16 IOSTANDARD LVCMOS33} [get_ports {HEATER[1]}]
set_property -dict {PACKAGE_PIN L15 IOSTANDARD LVCMOS33} [get_ports {HEATER[2]}]
set_property -dict {PACKAGE_PIN L16 IOSTANDARD LVCMOS33} [get_ports {HEATER[3]}]

## Configuration flash (S25FL128S, bank 14): weights stream from it after
## configuration. Its clock is CCLK (C8), driven through STARTUPE2.
set_property -dict {PACKAGE_PIN M13 IOSTANDARD LVCMOS33} [get_ports {QSPI_CS_N}]
set_property -dict {PACKAGE_PIN K17 IOSTANDARD LVCMOS33} [get_ports {QSPI_DQ[0]}]
set_property -dict {PACKAGE_PIN K18 IOSTANDARD LVCMOS33} [get_ports {QSPI_DQ[1]}]
set_property -dict {PACKAGE_PIN L14 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {QSPI_DQ[2]}]
set_property -dict {PACKAGE_PIN M15 IOSTANDARD LVCMOS33 PULLUP TRUE} [get_ports {QSPI_DQ[3]}]

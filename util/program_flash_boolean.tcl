# Write a bitstream, and optionally model weights, to the Boolean Board's
# configuration flash (S25FL128S, 16 MiB).
#
#   vivado -mode batch -source util/program_flash_boolean.tcl \
#          -tclargs <top_boolean.bit> [weights.bin]
#
# The bitstream goes at 0 (about 2.2 MB); the weights at 0x400000, where the
# firmware reads them (FLASH_WEIGHTS_BASE in sw/c/common/qspi.h), leaving
# 12 MiB for them. Programming over JTAG with the SRAM bitstream, as the
# other scripts do, leaves the flash untouched.
set bit  [lindex $argv 0]
set data [lindex $argv 1]
set mcs  "[file rootname $bit]_flash.mcs"

if {$data ne ""} {
  write_cfgmem -force -format mcs -size 16 -interface SPIx4 \
    -loadbit "up 0x0 $bit" -loaddata "up 0x400000 $data" -file $mcs
} else {
  write_cfgmem -force -format mcs -size 16 -interface SPIx4 \
    -loadbit "up 0x0 $bit" -file $mcs
}

open_hw_manager
connect_hw_server
open_hw_target
set dev [lindex [get_hw_devices xc7s50_0] 0]
current_hw_device $dev
refresh_hw_device -update_hw_probes false $dev

create_hw_cfgmem -hw_device $dev [lindex [get_cfgmem_parts {s25fl128sxxxxxx0-spi-x1_x2_x4}] 0]
set mem [get_property PROGRAM.HW_CFGMEM $dev]
set_property PROGRAM.ADDRESS_RANGE {use_file} $mem
set_property PROGRAM.FILES [list $mcs] $mem
set_property PROGRAM.PRM_FILE {} $mem
set_property PROGRAM.UNUSED_PIN_TERMINATION {pull-none} $mem
set_property PROGRAM.BLANK_CHECK 0 $mem
set_property PROGRAM.ERASE 1 $mem
set_property PROGRAM.CFG_PROGRAM 1 $mem
set_property PROGRAM.VERIFY 1 $mem
set_property PROGRAM.CHECKSUM 0 $mem

# Load the flash programming helper into the FPGA, then write the flash.
create_hw_bitstream -hw_device $dev [get_property PROGRAM.HW_CFGMEM_BITFILE $dev]
program_hw_devices $dev
refresh_hw_device $dev
program_hw_cfgmem -hw_cfgmem $mem
puts "Flash written from $mcs. Reprogram the FPGA (or power-cycle) to run."

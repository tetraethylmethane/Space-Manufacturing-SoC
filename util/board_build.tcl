# Implement the open FuseSoC project for the board (default hierarchy
# handling) and write the bitstream and reports.
#   vivado -mode batch -source util/board_build.tcl -tclargs <project.xpr> [nobrampwr] [perf]
open_project [lindex $argv 0]
set opts [lrange $argv 1 end]
# "nobrampwr": opt_design without its BRAM power optimisation, which crashes
# Vivado 2025.1 on the triplicated core (C4); see util/hardening_build.tcl.
if {"nobrampwr" in $opts} {
  set_property -name {STEPS.OPT_DESIGN.ARGS.MORE OPTIONS} -value {-retarget -propconst -sweep -bufg_opt -shift_register_opt} -objects [get_runs impl_1]
}
# "perf": Vivado's timing-driven implementation strategy, with physical
# optimisation after routing, for designs that miss timing with the defaults.
# Synthesis keeps its defaults: the performance synthesis strategy turns off
# LUT sharing, and C4 then needs more LUTs than the device has.
if {"perf" in $opts} {
  set_property strategy {Vivado Synthesis Defaults} [get_runs synth_1]
  set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
  if {"nobrampwr" in $opts} {
    # opt_design takes either a directive or a list of steps, not both
    set_property STEPS.OPT_DESIGN.ARGS.DIRECTIVE Default [get_runs impl_1]
    set_property -name {STEPS.OPT_DESIGN.ARGS.MORE OPTIONS} -value {-retarget -propconst -sweep -bufg_opt -shift_register_opt -remap} -objects [get_runs impl_1]
  }
}
reset_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 1
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} { error "implementation failed" }
open_run impl_1
report_utilization -file util.rpt
report_timing_summary -max_paths 5 -file timing.rpt

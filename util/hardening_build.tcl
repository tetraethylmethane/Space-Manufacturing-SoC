# Implement the open FuseSoC project with the module hierarchy kept, so the
# per-block utilisation is real: with Vivado's default (rebuilt), logic is
# optimised across module boundaries and then reassigned, which makes the
# per-block numbers unreliable. Used for the hardening comparison
# (util/hardening_builds.ps1); the board build keeps the default.
#   vivado -mode batch -source util/hardening_build.tcl -tclargs <project.xpr> [MHz] [nobrampwr]
open_project [lindex $argv 0]
# Optional second argument: the clock in MHz, for the report only.
set_property STEPS.SYNTH_DESIGN.ARGS.FLATTEN_HIERARCHY none [get_runs synth_1]
# Optional third argument "nobrampwr": opt_design without its BRAM power
# optimisation. Vivado 2025.1 crashes in that step (EXCEPTION_ACCESS_VIOLATION
# after "Too many fanin/fanouts") on the triplicated core, C4. The other steps
# are opt_design's defaults; only the power estimate is affected.
if {[lindex $argv 2] eq "nobrampwr"} {
  set_property -name {STEPS.OPT_DESIGN.ARGS.MORE OPTIONS} -value {-retarget -propconst -sweep -bufg_opt -shift_register_opt} -objects [get_runs impl_1]
}
reset_run synth_1
launch_runs impl_1 -to_step route_design -jobs 1
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} { error "implementation failed" }
open_run impl_1
report_utilization -file util.rpt
report_utilization -hierarchical -hierarchical_depth 5 -file util_hier.rpt
report_timing_summary -max_paths 5 -file timing.rpt
report_power -file power.rpt

# KV260 camera -> gray JPEG design, sourced by the BSVTools Vivado flow with project_dir, project_name and top_module set
set script_dir [file dirname [file normalize [info script]]]
set constr_dir [file normalize [file join $script_dir .. constr]]
set_param general.maxThreads 8

read_xdc [file join $constr_dir kv260.xdc]
synth_design -top $top_module
source [file join $constr_dir clocks.xdc]
write_checkpoint -force $project_dir/${project_name}_synth.dcp
opt_design
place_design
phys_opt_design
route_design
report_timing_summary -file $project_dir/${project_name}_tim.rpt
report_utilization -file $project_dir/${project_name}_util.rpt
report_drc -file $project_dir/${project_name}_drc.rpt
report_clock_interaction -file $project_dir/${project_name}_clocks.rpt
report_methodology -file $project_dir/${project_name}_method.rpt
write_checkpoint -force $project_dir/${project_name}_route.dcp

set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -hold]]
puts "Final WNS: $wns, WHS: $whs"
write_bitstream -force $project_dir/${project_name}.bit
if {$wns < 0 || $whs < 0} { error "camera design failed timing, bitstream written for inspection" }

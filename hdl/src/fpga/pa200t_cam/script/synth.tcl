# PA200T camera -> JPEG -> UDP design. Sourced by the BSVTools Vivado flow with project_dir, project_name and
# top_module set; Vivado runs in the build directory.
set script_dir [file dirname [file normalize [info script]]]
set constr_dir [file normalize [file join $script_dir .. constr]]
set hdl_dir    [file normalize [file join $script_dir .. .. .. ..]]
set eth_dir    [file normalize [file join $hdl_dir .. dep verilog-ethernet]]
set_param general.maxThreads 8

# ROM image of the OV5640 sequencer, $readmemh resolves it relative to the working directory
file copy -force [file join $hdl_dir rom ov5640.hex] [pwd]

foreach name {system jtag mdio rgmii mipi} {
    read_xdc [file join $constr_dir ${name}.xdc]
}

synth_design -top $top_module
write_checkpoint -force $project_dir/${project_name}_synth.dcp

# verilog-ethernet CDC and IO timing constraints, each acts only on instances of its module
foreach path {
    syn/vivado/rgmii_phy_if.tcl
    syn/vivado/eth_mac_1g_rgmii.tcl
    syn/vivado/eth_mac_fifo.tcl
    lib/axis/syn/vivado/axis_async_fifo.tcl
    lib/axis/syn/vivado/sync_reset.tcl
} {
    source [file join $eth_dir $path]
}

# needs the PLL output clocks, which only exist after synthesis
source [file join $constr_dir cdc.xdc]

opt_design
report_utilization -file $project_dir/${project_name}_util1.rpt
place_design
phys_opt_design -directive AggressiveFanoutOpt
route_design
phys_opt_design
source [file join $hdl_dir src fpga pa200t_udp script refine_timing.tcl]

report_timing_summary -file $project_dir/${project_name}_tim3.rpt
report_utilization -file $project_dir/${project_name}_util3.rpt
report_utilization -hierarchical -file $project_dir/${project_name}_util3_hier.rpt
report_drc -file $project_dir/${project_name}_drc3.rpt
report_methodology -file $project_dir/${project_name}_method3.rpt
report_clock_interaction -file $project_dir/${project_name}_clocks3.rpt
write_checkpoint -force $project_dir/${project_name}_physopt.dcp

set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -hold]]
puts "Final WNS: $wns, WHS: $whs"
set bitstream_file [file join $project_dir ${project_name}_out_[format %.3f $wns]ns.bit]
write_bitstream -force -file $bitstream_file
if {$wns < 0 || $whs < 0} { error "camera design failed timing, bitstream written for inspection" }

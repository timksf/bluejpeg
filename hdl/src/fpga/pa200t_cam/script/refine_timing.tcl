# Preserve the RTL and clock constraints while refining a marginal routed design
proc setup_failed {} {
    set path [get_timing_paths -max_paths 1 -setup]
    if {![llength $path]} { error "Missing setup timing paths" }
    return [expr {[get_property SLACK $path] < 0}]
}

proc refine_timing {} {
    foreach step {
        {phys_opt_design -directive AggressiveExplore}
        {route_design -directive Explore}
        {phys_opt_design -directive AggressiveExplore}
    } {
        if {![setup_failed]} { return }
        puts "Timing refinement: $step"
        {*}$step
    }
    if {[setup_failed]} {
        # Reroute the worst endpoint net while retaining the rest of the design
        set path [get_timing_paths -max_paths 1 -setup]
        set endpoint [get_property ENDPOINT_PIN $path]
        set net [get_nets -of_objects $endpoint]
        if {[llength $net] != 1} { error "Missing critical endpoint net" }
        puts "Timing refinement: rerouting $net"
        route_design -unroute -nets $net
        route_design -directive Explore
        phys_opt_design -directive AggressiveExplore
    }
}

refine_timing

# OpenOCD session for the camera JPEG bitstream: PHY, UDP endpoint, encoder and gate set up, streaming left off.
# Defaults are the point-to-point link of the PA200T notes (host 10.0.50.1, FPGA 10.0.50.2), override with the
# cam_* variables before -f. Leaves the server running with Tcl RPC on port 6666.
adapter driver jlink
transport select jtag
adapter speed 1000
reset_config none

source [file join [file dirname [info script]] .. helpers.tcl]
source [file join [file dirname [info script]] ethernet.tcl]
source [file join [file dirname [info script]] bluejpeg_cam.tcl]
jtag newtap pa200t tap -irlen 3 -expected-id 0x0000402f
init
scan_chain
runtest 5

foreach {name value} {
    cam_mac          025041323030
    cam_local_ip     10.0.50.2
    cam_netmask      255.255.255.0
    cam_gateway      10.0.50.1
    cam_peer_ip      10.0.50.1
    cam_width        640
    cam_height       480
    cam_mdio_divider 125
} {
    if {![info exists $name]} { set $name $value }
}
cam_check_ids
bluej_mdio_init pa200t.tap $cam_mdio_divider 0x3
bluej_phy_wait_link pa200t.tap 1 10000 0x3
bluej_eth_setup pa200t.tap $cam_mac $cam_local_ip $cam_netmask $cam_gateway $cam_peer_ip 5000 5001 0x3
bluej_eth_status pa200t.tap 0x3
cam_jpeg_setup $cam_width $cam_height
echo "camera setup complete: sensor [cam_id], cam_stream 1 starts streaming to $cam_peer_ip:5001"

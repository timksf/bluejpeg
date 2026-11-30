# PHY management and UDP endpoint over the BlueJ bus, sourced after ../helpers.tcl.

# MDIO (Clause 22) master, mapped at 0x1000 on the system bus.
# Registers: ADDRESS 0x00, WRITE_DATA 0x04, COMMAND 0x08, STATUS 0x0c,
#            READ_DATA 0x10, DIVIDER 0x14, PHY_RESET 0x18 (offsets from base).
# PA200T-Starlite: RTL8211FD at PHY address 1 (PHYAD[2:0] = 001).
set bluej_mdio_base 0x1000

proc bluej_mdio_reg {offset} {
    global bluej_mdio_base
    return [expr {$bluej_mdio_base + $offset}]
}

# Set the MDC divider and pulse the PHY reset.
# MDC = f_clk / (2 * divider), 100 gives 1 MHz at 200 MHz, leaving a 500 ns
# high phase for the PHY's 300 ns max MDIO output delay.
# RTL8211F: reset low >= 10 ms, then wait >= 30 ms before MDIO access.
proc bluej_mdio_init {tap {divider 100} {instruction 0x23}} {
    bluej_bus_access $tap $instruction 1 [bluej_mdio_reg 0x14] $divider
    bluej_bus_access $tap $instruction 1 [bluej_mdio_reg 0x18] 0
    sleep 20
    bluej_bus_access $tap $instruction 1 [bluej_mdio_reg 0x18] 1
    sleep 100
}

proc bluej_mdio_wait {tap instruction} {
    for {set poll 0} {$poll < 100} {incr poll} {
        set status [bluej_bus_access $tap $instruction 0 [bluej_mdio_reg 0x0c] 0]
        if {($status & 1) == 0} {
            return $status
        }
    }
    error "MDIO busy timeout"
}

proc bluej_mdio_start {tap phy reg command instruction} {
    if {$phy < 0 || $phy > 31 || $reg < 0 || $reg > 31} {
        error "expected PHY and register addresses in 0..31"
    }
    # clear DONE and NO_ACK, then issue the command
    bluej_bus_access $tap $instruction 1 [bluej_mdio_reg 0x0c] 6
    bluej_bus_access $tap $instruction 1 [bluej_mdio_reg 0x00] [expr {($phy << 8) | $reg}]
    bluej_bus_access $tap $instruction 1 [bluej_mdio_reg 0x08] $command
    return [bluej_mdio_wait $tap $instruction]
}

# Returns the 16-bit register value. Errors if the PHY does not acknowledge.
proc bluej_mdio_read {tap phy reg {instruction 0x23}} {
    set status [bluej_mdio_start $tap $phy $reg 1 $instruction]
    if {$status & 4} {
        error [format "MDIO read phy %d reg %d: no ACK (PHY in reset or wrong address?)" $phy $reg]
    }
    set value [bluej_bus_access $tap $instruction 0 [bluej_mdio_reg 0x10] 0]
    echo [format "mdio  phy %d reg %2d: 0x%04x" $phy $reg $value]
    return $value
}

proc bluej_mdio_write {tap phy reg data {instruction 0x23}} {
    bluej_bus_access $tap $instruction 1 [bluej_mdio_reg 0x04] [expr {$data & 0xffff}]
    bluej_mdio_start $tap $phy $reg 2 $instruction
    echo [format "mdio  phy %d reg %2d <- 0x%04x" $phy $reg [expr {$data & 0xffff}]]
}

# UDP endpoint at 0x2000
# Register maps: dep/blueethernet/docs/registers.md.

set bluej_eth_base 0x2000

proc bluej_ip {dotted} {
    set parts [split $dotted .]
    if {[llength $parts] != 4} {
        error "expected a dotted IPv4 address, got $dotted"
    }
    set value 0
    foreach part $parts {
        if {![string is integer -strict $part] || $part < 0 || $part > 255} {
            error "expected a dotted IPv4 address, got $dotted"
        }
        set value [expr {($value << 8) | $part}]
    }
    return $value
}

proc bluej_eth_write {tap offset data instruction} {
    global bluej_eth_base
    bluej_bus_access $tap $instruction 1 [expr {$bluej_eth_base + $offset}] $data
}

proc bluej_eth_read {tap offset instruction} {
    global bluej_eth_base
    return [bluej_bus_access $tap $instruction 0 [expr {$bluej_eth_base + $offset}] 0]
}

# Program addresses with the MAC stopped, clear the ARP cache, then enable
# TX and RX with the standard 12-byte inter-frame gap.
# mac: 12 hex digits, e.g. 025041323030 for 02:50:41:32:30:30.
proc bluej_eth_setup {tap mac local_ip netmask gateway peer_ip src_port dst_port {instruction 0x23}} {
    set mac [string map {: ""} $mac]
    if {![string is xdigit -strict $mac] || [string length $mac] != 12} {
        error "expected a 48-bit MAC address"
    }
    bluej_eth_write $tap 0x04 0 $instruction
    scan [string range $mac 4 11] %x mac_low
    scan [string range $mac 0 3]  %x mac_high
    bluej_eth_write $tap 0x08 $mac_low  $instruction
    bluej_eth_write $tap 0x0c $mac_high $instruction
    bluej_eth_write $tap 0x10 [bluej_ip $local_ip] $instruction
    bluej_eth_write $tap 0x14 [bluej_ip $gateway]  $instruction
    bluej_eth_write $tap 0x18 [bluej_ip $netmask]  $instruction
    bluej_eth_write $tap 0x1c [bluej_ip $peer_ip]  $instruction
    bluej_eth_write $tap 0x20 [expr {($dst_port << 16) | ($src_port & 0xffff)}] $instruction
    bluej_eth_write $tap 0x28 1 $instruction
    bluej_eth_write $tap 0x30 0xffffffff $instruction
    bluej_eth_write $tap 0x34 0xffffffff $instruction
    bluej_eth_write $tap 0x04 0x0c03 $instruction
    echo [format "eth   %s mac %s -> peer %s, udp %d -> %d" $local_ip $mac $peer_ip $src_port $dst_port]
}

# Prints machine-readable "ETH <name> <value>" lines.
proc bluej_eth_status {tap {instruction 0x23}} {
    foreach {offset name} {0x2c STATUS 0x30 PROTOCOL_EVENTS 0x34 MAC_EVENTS} {
        echo [format "ETH %s 0x%08x" $name [bluej_eth_read $tap $offset $instruction]]
    }
}

# Waits for the PHY link (BMSR bit 2) and returns the speed in Mb/s from the
# RTL8211F PHYSR (page 0xa43, register 0x1a, bits 5:4).
proc bluej_phy_wait_link {tap phy {timeout_ms 10000} {instruction 0x23}} {
    for {set waited 0} {$waited < $timeout_ms} {incr waited 250} {
        # BMSR link status latches low, the second read is current
        bluej_mdio_read $tap $phy 1 $instruction
        if {[bluej_mdio_read $tap $phy 1 $instruction] & 4} {
            bluej_mdio_write $tap $phy 31 0xa43 $instruction
            set physr [bluej_mdio_read $tap $phy 0x1a $instruction]
            bluej_mdio_write $tap $phy 31 0 $instruction
            set speed [lindex {10 100 1000 0} [expr {($physr >> 4) & 3}]]
            echo [format "PHY link up, %d Mb/s, %s duplex" $speed [expr {($physr & 8) ? "full" : "half"}]]
            return $speed
        }
        sleep 250
    }
    error "PHY link did not come up within $timeout_ms ms"
}

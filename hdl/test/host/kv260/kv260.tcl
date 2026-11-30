# Register access for the KV260 camera design over the PL TAP (USER4), for xsdb. Sourced by imx219.tcl.
connect
after 1000
jtag targets -set -filter {name =~ "xck26"}
set kv_seq [jtag sequence]

# bit strings are LSB first
proc kv_bits {value width} {
    set s ""
    for {set i 0} {$i < $width} {incr i} { append s [expr {($value >> $i) & 1}] }
    return $s
}
proc kv_value {bits first last} { return [expr 0b[string reverse [string range $bits $first $last]]] }

# BlueJ bus bridge, LSB first: resp[1:0] strb[3:0] data[31:0] addr[31:0] write dropped busy valid error ignore
proc kv_request {write addr data} { return "11[kv_bits 15 4][kv_bits $data 32][kv_bits $addr 32]${write}00000" }
set kv_ignore "[string repeat 0 75]1"

# every scan also returns the response of the request before it
proc kv_scans {list} {
    global kv_seq
    $kv_seq clear
    $kv_seq irshift -state IRUPDATE -int 12 0x923
    foreach bits $list {
        $kv_seq drshift -state IDLE -capture -bits 76 $bits
        $kv_seq state IDLE 32
    }
    set r [$kv_seq run -bits]
    return [expr {[llength $list] == 1 ? [list $r] : $r}]
}
proc kv_check {r addr} {
    if {[string index $r 71]} { error [format "request dropped at 0x%x" $addr] }
    if {![string index $r 73]} { error [format "no response at 0x%x" $addr] }
    if {[string index $r 74] || [kv_value $r 0 1] != 0} { error [format "bus error at 0x%x" $addr] }
    return [kv_value $r 6 37]
}
proc bus_access {write addr data} {
    global kv_ignore
    return [kv_check [lindex [kv_scans [list [kv_request $write $addr $data] $kv_ignore]] 1] $addr]
}
proc bus_rd {addr} { return [bus_access 0 $addr 0] }
proc bus_wr {addr data} { bus_access 1 $addr $data; return }

# words of consecutive addresses in chunks of one JTAG sequence
proc bus_rd_block {addr words {chunk 256}} {
    global kv_ignore
    set out {}
    while {$words > 0} {
        set n [expr {min($words, $chunk)}]
        set list {}
        for {set i 0} {$i < $n} {incr i} { lappend list [kv_request 0 [expr {$addr + 4 * $i}] 0] }
        lappend list $kv_ignore
        set r [kv_scans $list]
        for {set i 0} {$i < $n} {incr i} { lappend out [kv_check [lindex $r [expr {$i + 1}]] [expr {$addr + 4 * $i}]] }
        incr addr [expr {4 * $n}]
        incr words -$n
    }
    return $out
}

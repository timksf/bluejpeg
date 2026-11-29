# Register helpers for the camera JPEG system (src/fpga/pa200t_cam), sourced after udp/helpers.tcl.
# Bus map: SYS 0x0000, MDIO 0x1000, ETH 0x2000, JPEG 0x4000, CAM 0x8000 (SCCB 0x8080, CSI-2 receiver 0x8400).
set cam_tap   pa200t.tap
set cam_instr 0x3
set cam_hz    125000000

proc cam_bus_rd {address} {
    global cam_tap cam_instr
    return [bluej_bus_access $cam_tap $cam_instr 0 $address 0]
}

proc cam_bus_wr {address value} {
    global cam_tap cam_instr
    bluej_bus_access $cam_tap $cam_instr 1 $address $value
}

#system registers (CamJpegRegs.bsv)
proc cam_sys_reg {name} {
    set offsets {MIV 0x00 CTRL 0x04 STS 0x08 FRMSZ 0x0c FRENC 0x10 FRSKIP 0x14 FRBAD 0x18 FRSENT 0x1c PERIOD 0x20
                 INSTL 0x24 PKTS 0x28}
    return [dict get $offsets $name]
}
proc cam_sys_rd {name} { return [cam_bus_rd [cam_sys_reg $name]] }
proc cam_sys_wr {name value} { cam_bus_wr [cam_sys_reg $name] $value }

#encoder, sensor and receiver registers by offset
proc cam_jpeg_rd {offset} { return [cam_bus_rd [expr {0x4000 + $offset}]] }
proc cam_jpeg_wr {offset value} { cam_bus_wr [expr {0x4000 + $offset}] $value }
proc cam_rd {offset} { return [cam_bus_rd [expr {0x8000 + $offset}]] }
proc cam_wr {offset value} { cam_bus_wr [expr {0x8000 + $offset}] $value }
proc rx_rd {offset} { return [cam_rd [expr {0x400 + $offset}]] }
proc rx_wr {offset value} { cam_wr [expr {0x400 + $offset}] $value }

#SCCB through the bluei2c block at CAM 0x80
proc cam_i2c_wait {{timeout_ms 1000}} {
    for {set t 0} {$t < $timeout_ms} {incr t} {
        set s [cam_rd 0x90]
        if {!($s & 1)} { return $s }
    }
    error "I2C busy timeout"
}

proc cam_i2c_access {op reg {value 0}} {
    cam_wr 0x90 0x6
    cam_wr 0x84 [expr {(($reg & 0xffff) << 16) | 0x3c}]
    cam_wr 0x88 [expr {$value & 0xff}]
    cam_wr 0x8c $op
    set s [cam_i2c_wait]
    if {$s & 4} { error [format "SCCB NACK at 0x%04x" $reg] }
    return [expr {[cam_rd 0x94] & 0xff}]
}

proc cam_sccb_write {reg value} { cam_i2c_access 2 $reg $value }
proc cam_sccb_read {reg} { return [cam_i2c_access 1 $reg] }
proc cam_id {} { return [format "0x%02x%02x" [cam_sccb_read 0x300a] [cam_sccb_read 0x300b]] }

#sequences of rom/ov5640.hex by entry
array set cam_seq_entry {boot 0 pattern_on 257 pattern_off 259 stream_off 261 stream_on 263 fps5 265 fps30 268}

proc cam_seq_status {} { return [cam_rd 0xa0] }

proc cam_seq {name {timeout_ms 5000}} {
    global cam_seq_entry
    set entry [expr {[info exists cam_seq_entry($name)] ? $cam_seq_entry($name) : $name}]
    cam_i2c_wait
    cam_wr 0xa4 $entry
    for {set t 0} {$t < $timeout_ms} {incr t} {
        set s [cam_seq_status]
        if {!($s & 1)} { break }
    }
    if {$s & 1}    { error "sequence $name still running" }
    if {$s & 4}    { error [format "sequence %s stopped at a NACK at entry %d" $name [expr {$s >> 16}]] }
    if {!($s & 2)} { error "sequence $name did not finish" }
}

proc cam_pattern {on} { cam_seq [expr {$on ? "pattern_on" : "pattern_off"}] }

#reset the sensor and run the boot sequence again
proc cam_bringup {} {
    cam_wr 0x04 0
    sleep 20
    cam_wr 0x04 1
    sleep 30
    cam_seq boot
    #receiver LP settle time for 111 Mb/s
    rx_wr 0x0c 12
    echo "sensor [cam_id] booted"
}

proc cam_check_ids {} {
    set sys  [expr {[cam_sys_rd MIV] & 0xfff}]
    set jpeg [expr {[cam_jpeg_rd 0x00] & 0xfff}]
    set cam  [cam_rd 0x00]
    set rx   [rx_rd 0x00]
    if {$sys != 4 || $jpeg != 1 || $cam != 0x4d495049} {
        error [format "unexpected module IDs: SYS %d JPEG %d CAM %08x RX %08x" $sys $jpeg $cam $rx]
    }
    echo "camera system, JPEG and sensor map IDs verified"
}

#encoder and gate frame size, YUYV long packets only (data type 0x1e), encoder interrupt on frame done
proc cam_jpeg_setup {{width 640} {height 480}} {
    if {$width <= 0 || $width > 1920 || ($width & 15) || ($height & 7)} { error "width must be a multiple of 16 up to 1920, height a multiple of 8" }
    cam_check_ids
    cam_sys_wr CTRL 0
    set deadline [expr {[clock milliseconds] + 10000}]
    while {[cam_sys_rd STS] & 0x7} {
        if {[clock milliseconds] >= $deadline} { error "frame still running" }
        sleep 10
    }
    while {!([cam_jpeg_rd 0x08] & 1)} {
        if {[clock milliseconds] >= $deadline} { error "encoder tables not ready" }
        sleep 10
    }
    set s [cam_seq_status]
    if {!($s & 2) || ($s & 4)} { echo [format "warning: sensor boot sequence status %08x" $s] }
    cam_jpeg_wr 0x0c [expr {($height << 16) | $width}]
    cam_jpeg_wr 0x18 3
    cam_jpeg_wr 0x1c 1
    cam_sys_wr FRMSZ [expr {($height << 16) | $width}]
    #the receiver also checks every frame against the gate's size, two bytes per pixel
    rx_wr 0x20 [expr {0xf | (0x1e << 8) | (0x3f << 16)}]
    rx_wr 0x24 [expr {(($width * 2) << 16) | $height}]
}

proc cam_stream {enable} { cam_sys_wr CTRL [expr {$enable ? 1 : 0}] }
proc cam_single {} { cam_sys_wr CTRL 2 }

#encoder cycle counts are in its own clock, cam_enc_hz is 200000000 on the 1080p bitstream
proc cam_report {} {
    global cam_hz cam_enc_hz
    set enc_hz [expr {[info exists cam_enc_hz] ? $cam_enc_hz : $cam_hz}]
    foreach name {STS FRMSZ FRENC FRSKIP FRBAD FRSENT PERIOD INSTL PKTS} {
        set v($name) [cam_sys_rd $name]
        echo [format "%-8s %u" $name $v($name)]
    }
    if {$v(PERIOD)} {
        echo [format "frame period %.3f ms, %.2f fps" [expr {1000.0 * $v(PERIOD) / $cam_hz}] [expr {double($cam_hz) / $v(PERIOD)}]]
    }
    #the encoder counts from the current frame's start
    echo [format "JPEG %u bytes, %.3f ms since the frame start" [cam_jpeg_rd 0x38] [expr {1000.0 * [cam_jpeg_rd 0x44] / $enc_hz}]]
    foreach {offset name} {0x18 BYTE_CLK_KHZ 0x88 AXIS_FRAMES 0x90 AXIS_FRAME_LINES 0x6c CRC_ERRORS 0x64 ECC_ERRORS 0x4c OVERFLOWS 0x7c AXIS_DROPS 0x78 FRAME_ERRORS} {
        echo [format "RX %-16s %u" $name [rx_rd $offset]]
    }
}

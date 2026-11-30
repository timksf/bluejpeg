# Raspberry Pi Camera v2 (IMX219) on the KV260 camera design:
#   xsdb
#   source hdl/test/host/kv260/imx219.tcl
#   cam_start                 sensor, receiver, encoder and gate, streaming on
#   cam_report                counters
#   cam_snapshot shot.jpg     one JPEG from the frame memory
source [file join [file dirname [info script]] kv260.tcl]

set cam_hz 125000000
set imx    0x10

# SYS (CamJpegRegs) 0x0, encoder 0x4000, CAM 0x8000 with I2C at 0x80 and the receiver at 0x400, FRAME 0x80000
proc sys_rd {o} { return [bus_rd $o] }
proc sys_wr {o v} { bus_wr $o $v }
proc jpeg_rd {o} { return [bus_rd [expr {0x4000 + $o}]] }
proc jpeg_wr {o v} { bus_wr [expr {0x4000 + $o}] $v }
proc cam_rd {o} { return [bus_rd [expr {0x8000 + $o}]] }
proc cam_wr {o v} { bus_wr [expr {0x8000 + $o}] $v }
proc rx_rd {o} { return [cam_rd [expr {0x400 + $o}]] }
proc rx_wr {o v} { cam_wr [expr {0x400 + $o}] $v }
proc mem_rd {o} { return [bus_rd [expr {0x80000 + $o}]] }
proc mem_wr {o v} { bus_wr [expr {0x80000 + $o}] $v }

# every I2C access is a 16-bit register with 8-bit data
proc i2c_access {op dev reg {value 0}} {
    cam_wr 0x90 6
    cam_wr 0x84 [expr {(($reg & 0xffff) << 16) | $dev}]
    cam_wr 0x88 [expr {$value & 0xff}]
    cam_wr 0x8c $op
    for {set t 0} {$t < 200} {incr t} {
        set s [cam_rd 0x90]
        if {!($s & 1) && ($s & 2)} { break }
    }
    if {$s & 1} { error [format "I2C busy, STATUS 0x%02x" $s] }
    if {$s & 4} { error [format "I2C NACK from 0x%02x" $dev] }
    return [expr {[cam_rd 0x94] & 0xff}]
}
proc imx_wr {reg value} { global imx; i2c_access 2 $imx $reg $value; return }
proc imx_rd {reg} { global imx; return [i2c_access 1 $imx $reg] }
proc imx_wr16 {reg value} { imx_wr $reg [expr {$value >> 8}]; imx_wr [expr {$reg + 1}] [expr {$value & 0xff}] }

# the camera is on channel 2 of the I2C switch at 0x74, which takes the last byte written as its channel mask
proc cam_power {} {
    cam_wr 4 0; after 100
    cam_wr 4 1; after 100
    i2c_access 2 0x74 0x0404 4
}

# full frame 3280 x 2464 in RAW8 (DT 0x2a) on two lanes, 24 MHz EXCK, 912 Mb/s per lane
proc imx_setup {{vts 2534}} {
    imx_wr 0x0100 0
    foreach {r v} {
        0x30eb 0x0c 0x30eb 0x05 0x300a 0xff 0x300b 0xff 0x30eb 0x05 0x30eb 0x09
        0x0114 0x01 0x0128 0x00 0x012a 0x18 0x012b 0x00
        0x0301 0x05 0x0303 0x01 0x0304 0x03 0x0305 0x03 0x0306 0x00 0x0307 0x39 0x030b 0x01
        0x455e 0x00 0x471e 0x4b 0x4767 0x0f 0x4750 0x14 0x4540 0x00 0x47b4 0x14 0x4713 0x30
        0x478b 0x10 0x478f 0x10 0x4793 0x10 0x4797 0x0e 0x479b 0x0e
        0x0170 0x01 0x0171 0x01 0x0174 0x00 0x0175 0x00
        0x018c 0x08 0x018d 0x08 0x0309 0x08
    } { imx_wr $r $v }
    foreach {r v} "0x030c 114 0x0160 $vts 0x0162 3448 0x0164 0 0x0166 3279 0x0168 0 0x016a 2463 0x016c 3280 0x016e 2464 0x0624 3280 0x0626 2464" { imx_wr16 $r $v }
    imx_exposure 2000 180
}
# exposure in lines, analog gain 256 / (256 - gain)
proc imx_exposure {lines gain} { imx_wr16 0x015a $lines; imx_wr 0x0157 $gain }
# 0 image, 1 solid, 2 color bars, 3 fading gray bars, 4 PN9
proc imx_pattern {n} { imx_wr16 0x0600 $n }
proc imx_stream {on} { imx_wr 0x0100 $on }

proc cam_clear {} {
    foreach o {0x4c 0x50 0x54 0x58 0x5c 0x60 0x64 0x68 0x6c 0x70 0x74 0x78 0x7c 0x80 0x84 0x88 0x8c} { rx_wr $o 0 }
    rx_wr 0x48 0xf
}

# the gray image is 1640 x 1232, the receiver checks RAW8 frames of 2464 lines with 3280 bytes
proc cam_start {{pattern 0}} {
    if {[sys_rd 0] != 0x20004 || [cam_rd 0] != 0x4d495049} { error "not the KV260 camera design" }
    sys_wr 0x04 0
    cam_power
    puts [format "sensor %02x%02x" [imx_rd 0] [imx_rd 1]]
    imx_setup
    imx_pattern $pattern
    while {!([jpeg_rd 0x08] & 1)} { after 10 }
    set size [expr {(1232 << 16) | 1640}]
    jpeg_wr 0x0c $size
    sys_wr 0x0c $size
    rx_wr 0x0c 6
    rx_wr 0x20 [expr {0xf | (0x2a << 8) | (0x3f << 16)}]
    rx_wr 0x24 [expr {(3280 << 16) | 2464}]
    imx_stream 1
    sys_wr 0x04 1
    after 1000
    cam_clear
}
proc cam_stop {} { sys_wr 0x04 0; imx_stream 0 }

proc cam_report {} {
    global cam_hz
    foreach {n o} {FRIN 0x2c FRENC 0x10 FRSKIP 0x14 FRBAD 0x18 FRSENT 0x1c PERIOD 0x20 INSTL 0x24} { set v($n) [sys_rd $o] }
    puts [format "gate    in %u encoded %u skipped %u bad %u sent %u, %.2f fps, input stalls %u" $v(FRIN) $v(FRENC) $v(FRSKIP) $v(FRBAD) $v(FRSENT) [expr {$v(PERIOD) ? double($cam_hz) / $v(PERIOD) : 0}] $v(INSTL)]
    puts [format "encoder %u bytes, %u cycles" [jpeg_rd 0x38] [jpeg_rd 0x44]]
    foreach {n o} {frames 0x50 crc_ok 0x68 crc 0x6c ecc1 0x60 ecc 0x64 tmo 0x70 ferr 0x78 drops 0x7c ovf 0x4c lines 0x34} { set c($n) [rx_rd $o] }
    puts [format "rx      %u kHz, frames %u, lines ok %u, crc %u ecc1 %u ecc %u timeouts %u frame errors %u drops %u overflows %u, %u lines" [rx_rd 0x18] $c(frames) $c(crc_ok) $c(crc) $c(ecc1) $c(ecc) $c(tmo) $c(ferr) $c(drops) $c(ovf) $c(lines)]
}

proc cam_snapshot {path} {
    mem_wr 0 1
    for {set t 0} {$t < 200} {incr t} {
        if {![mem_rd 0] && ([mem_rd 4] & 1)} { break }
        after 10
    }
    if {$t == 200} { error "no frame captured" }
    set size [mem_rd 8]
    if {$size > 262144} { error "JPEG of $size bytes does not fit the frame memory" }
    set words [bus_rd_block 0xc0000 [expr {($size + 3) / 4}]]
    set f [open $path wb]
    puts -nonewline $f [string range [binary format i* $words] 0 [expr {$size - 1}]]
    close $f
    puts "$path: $size bytes"
}

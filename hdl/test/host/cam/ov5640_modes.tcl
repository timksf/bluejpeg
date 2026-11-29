# OV5640 modes for the camera JPEG system, source after bluejpeg_cam.tcl.
#
# cam_1080p30 switches the sensor to 1920 x 1080 YUV422 at 30 frames/s, cam_mode_1080p also sets the encoder and the
# frame gate to that size. Run them on the 200 MHz bitstream (mkPA200T_CAM_JPEG_Top200).
#
# Lane rate 667 Mb/s (byte clock 83.3 MHz): 1920 x 16 bits per line need 516 Mb/s per lane at 30 frames/s with
# HTS 2500 and VTS 1120. Line sync packets stay off (0x4800 = 0x04) and the receiver's LP settle time is 6 cycles,
# since at this lane rate only 2 to 10 work (111 Mb/s needs 10 to 60, cam_bringup restores 12).

# cam_1080p30: 1080p30 YUV422 the way the Linux ov5640 driver builds it (drivers/media/i2c/ov5640.c, v5.5): the YUV
# boot table with its ISP tuning first, then the driver's 1080p table (full-size window, then the 1920 x 1080 crop
# with AEC limits for VTS 1120), binning off, HTS 2500 / VTS 1120 and the 667 Mb/s PLL (Digilent's Pcam 5C values with
# the pre-divider adapted to the 23.8 MHz MCLK).
proc cam_1080p30 {} {
    cam_bringup
    cam_sccb_write 0x3008 0x42
    cam_sccb_write 0x3c07 0x08
    cam_sccb_write 0x3c09 0x1c
    cam_sccb_write 0x3c0a 0x9c
    cam_sccb_write 0x3c0b 0x40
    cam_sccb_write 0x3814 0x11
    cam_sccb_write 0x3815 0x11
    cam_sccb_write 0x3800 0x00
    cam_sccb_write 0x3801 0x00
    cam_sccb_write 0x3802 0x00
    cam_sccb_write 0x3803 0x00
    cam_sccb_write 0x3804 0x0a
    cam_sccb_write 0x3805 0x3f
    cam_sccb_write 0x3806 0x07
    cam_sccb_write 0x3807 0x9f
    cam_sccb_write 0x3810 0x00
    cam_sccb_write 0x3811 0x10
    cam_sccb_write 0x3812 0x00
    cam_sccb_write 0x3813 0x04
    cam_sccb_write 0x3618 0x04
    cam_sccb_write 0x3612 0x29
    cam_sccb_write 0x3708 0x21
    cam_sccb_write 0x3709 0x12
    cam_sccb_write 0x370c 0x00
    cam_sccb_write 0x3a02 0x03
    cam_sccb_write 0x3a03 0xd8
    cam_sccb_write 0x3a08 0x01
    cam_sccb_write 0x3a09 0x27
    cam_sccb_write 0x3a0a 0x00
    cam_sccb_write 0x3a0b 0xf6
    cam_sccb_write 0x3a0e 0x03
    cam_sccb_write 0x3a0d 0x04
    cam_sccb_write 0x3a14 0x03
    cam_sccb_write 0x3a15 0xd8
    cam_sccb_write 0x4001 0x02
    cam_sccb_write 0x4004 0x06
    cam_sccb_write 0x4407 0x04
    cam_sccb_write 0x460b 0x35
    cam_sccb_write 0x460c 0x22
    cam_sccb_write 0x3824 0x02
    cam_sccb_write 0x5001 0x83
    cam_sccb_write 0x3c07 0x07
    cam_sccb_write 0x3c08 0x00
    cam_sccb_write 0x3c09 0x1c
    cam_sccb_write 0x3c0a 0x9c
    cam_sccb_write 0x3c0b 0x40
    cam_sccb_write 0x3800 0x01
    cam_sccb_write 0x3801 0x50
    cam_sccb_write 0x3802 0x01
    cam_sccb_write 0x3803 0xb2
    cam_sccb_write 0x3804 0x08
    cam_sccb_write 0x3805 0xef
    cam_sccb_write 0x3806 0x05
    cam_sccb_write 0x3807 0xf1
    cam_sccb_write 0x3612 0x2b
    cam_sccb_write 0x3708 0x64
    cam_sccb_write 0x3a02 0x04
    cam_sccb_write 0x3a03 0x60
    cam_sccb_write 0x3a08 0x01
    cam_sccb_write 0x3a09 0x50
    cam_sccb_write 0x3a0a 0x01
    cam_sccb_write 0x3a0b 0x18
    cam_sccb_write 0x3a0e 0x03
    cam_sccb_write 0x3a0d 0x04
    cam_sccb_write 0x3a14 0x04
    cam_sccb_write 0x3a15 0x60
    cam_sccb_write 0x4407 0x04
    cam_sccb_write 0x460b 0x37
    cam_sccb_write 0x460c 0x20
    cam_sccb_write 0x3824 0x04
    cam_sccb_write 0x4005 0x1a
    #horizontal binning of the boot table off, flip as in the boot table
    cam_sccb_write 0x3820 0x46
    cam_sccb_write 0x3821 0x00
    #output 1920 x 1080, HTS 2500, VTS 1120
    cam_sccb_write 0x3808 0x07
    cam_sccb_write 0x3809 0x80
    cam_sccb_write 0x380a 0x04
    cam_sccb_write 0x380b 0x38
    cam_sccb_write 0x380c 0x09
    cam_sccb_write 0x380d 0xc4
    cam_sccb_write 0x380e 0x04
    cam_sccb_write 0x380f 0x60
    #PLL: 23.8 MHz / 3 * 84 = 667 Mb/s per lane, 8-bit MIPI
    cam_sccb_write 0x3034 0x18
    cam_sccb_write 0x3035 0x11
    cam_sccb_write 0x3036 0x54
    cam_sccb_write 0x3037 0x13
    cam_sccb_write 0x3108 0x01
    cam_sccb_write 0x4837 0x0e
    cam_sccb_write 0x4800 0x04
    cam_sccb_write 0x3008 0x02
    rx_wr 0x0c 6
}

proc cam_mode_1080p {} {
    cam_1080p30
    cam_pattern 0
    cam_jpeg_setup 1920 1080
}

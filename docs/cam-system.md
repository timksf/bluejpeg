# Camera system

OV5640 camera on the PA200T's MIPI connector J4, encoded frame by frame and streamed as JPEG over UDP.
Board-independent logic is in `hdl/src/system_cam`, the board top with clocks, pins and constraints in
`hdl/src/fpga/pa200t_cam`. The CSI-2 receiver comes from [bluemipi](https://github.com/timksf/bluemipi), the SCCB
master and its boot sequencer from [bluei2c](https://github.com/timksf/bluei2c), the Xilinx primitives from
[bluetech](https://github.com/timksf/bluetech).

```text
OV5640 (J4) -> DphyRx7 -> CSI-2 receiver -> YUV422 to 4:4:4 -> frame gate -> BlueJPEG -> UDP packetizer -> RGMII
  ^ MCLK 23.8 MHz, RESETB, SCCB (boot sequence from hdl/rom/ov5640.hex)
```

## Data path

- The sensor sends YUV422 (data type 0x1E) over two lanes. The receiver delivers one beat of two bytes per pixel
  on AXI4-Stream, `tuser` on the first beat of a frame and `tlast` at the end of every line.
- The converter repeats the chroma of each pixel pair for both pixels and produces `{Y, Cb, Cr}`. `CTRL.ORDER`
  selects the byte order, the boot sequence sets the sensor to YUYV (`0x4300 = 0x30`).
- A frame start that finds the gate enabled and the encoder idle starts the encoder, and the gate passes exactly
  `FRMSZ` pixels of that frame. Frames that start while the encoder is still busy are skipped and counted. A
  line of the wrong length or an early frame start ends the pass, the rest of the frame is filled with black and
  the frame is counted as bad, so the encoder always finishes. Lines after the frame height are dropped. The
  camera stream is drained at all times, so the receiver never backs up.
- JPEG datagrams leave on UDP port 5001 in the format of the [UDP system](udp-system.md), so `recv_jpeg.py`
  reassembles them.

The camera does not wait: every frame start finds the encoder either idle (frame encoded) or still busy with the
previous frame (frame skipped). Encoding every frame needs the encoder to finish a frame, including its last strip
and the JPEG tail, within the camera's vertical blanking. Removing the skip, for example by buffering the start
of the next frame while the encoder flushes, is further work.

## Build variants

| Top | Make options | Encoder | DCT | Pixel rate limit |
| --- | --- | --- | --- | --- |
| `mkPA200T_CAM_JPEG_Top` | `SYSTEM=cam` | 125 MHz system clock | 25 MHz | 41.7 Mpixel/s |
| `mkPA200T_CAM_JPEG_Top200` | `SYSTEM=cam TOP_MODULE=mkPA200T_CAM_JPEG_Top200` | 200 MHz behind a clock crossing | 25 MHz | 66.7 Mpixel/s |

The system clock (125 MHz) runs the RGMII endpoint, the receiver's control side, SCCB, the gate, the packetizer
and the JTAG register bus. 1080p30 needs 62.2 Mpixel/s and therefore the 200 MHz encoder.

## Bus map and registers

| Base | Size | Target |
| --- | --- | --- |
| `0x0000` | `0x1000` | SYS, the system registers in `CamJpegRegs.bsv` (module ID 4) |
| `0x1000` | `0x1000` | MDIO controller |
| `0x2000` | `0x1000` | ETH, the UDP/IP endpoint registers |
| `0x4000` | `0x2000` | JPEG, the encoder registers listed in the top-level README (module ID 1) |
| `0x8000` | `0x1000` | CAM: `CAM_ID` 0x00, `CAM_CTRL.RESET_N` 0x04, LP levels 0x10, SCCB at 0x80 (bluei2c), CSI-2 receiver at 0x400 (bluemipi) |

| Offset | Register | Contents |
| --- | --- | --- |
| `0x00` | MIV | Module ID and version |
| `0x04` | CTRL | Bit 0 EN encodes frames while set, bit 1 SINGLE encodes the next frame and clears itself, bits 3:2 ORDER (0 YUYV, 1 UYVY, 2 YVYU, 3 VYUY) |
| `0x08` | STS | Bit 0 passing pixels, bit 1 filling a bad frame, bit 2 encoder busy |
| `0x0c` | FRMSZ | Width in bits 15:0, height in bits 31:16, 640 × 480 after reset, must match the encoder's `IMSZ` |
| `0x10` to `0x20` | FRIN, FRENC, FRSKIP, FRBAD, FRSENT | Camera frame starts, encoded, skipped and bad frames, frames whose last packet was sent |
| `0x24` | PERIOD | Cycles between the last two encoded frame starts |
| `0x28`, `0x2c`, `0x30` | INSTL, OUTB, PKTS | Input stalls, JPEG bytes and UDP packets of the last frame |
| `0x34` | ENCCYC | Frame start to the last JPEG byte leaving the encoder |
| `0x38` | LINES | Lines of the last camera frame in bits 15:0, length of its last line in bits 31:16 |

## Simulating and building

Run from the repository root inside `nix develop ./nix`.

```sh
make -C hdl sim RUN_TEST=TestCamJpegSystem                       # camera model -> system -> UDP model
make -C hdl bitstream SYSTEM=cam                                 # encoder at 125 MHz
make -C hdl bitstream SYSTEM=cam TOP_MODULE=mkPA200T_CAM_JPEG_Top200
```

`TestCamJpegSystem` sends the 192 × 192 test image as a YUV422 camera stream. It checks that frames are not
encoded while disabled, that back-to-back frames are encoded or skipped with every encoded frame byte-identical
to the C++ reference (run on the same frame with the chroma repeated), that a frame with a short line is completed
and counted as bad, and the UYVY byte order through `SINGLE`.

## Running on the board

The sensor boots from the sequencer ROM after configuration. The session script sets up the PHY, the UDP
endpoint, the encoder and the gate and leaves OpenOCD running. Its defaults are the point-to-point link with the
host at 10.0.50.1 and the board at 10.0.50.2, and 640 × 480. Every session writes its frame size into the encoder
and the gate, so a 1080p session sets `cam_width` and `cam_height` before the script.

```sh
openocd -f hdl/test/host/udp/pa200t_load.tcl -c 'pld load 0 /path/to/image.bit' -c shutdown
nmcli con up fpga-p2p
openocd -f hdl/test/host/cam/bluejpeg_cam_jlink.tcl
python3 hdl/test/host/cam/cam_view.py                  # live view, inside nix develop ./nix (ffplay)
python3 hdl/test/host/udp/recv_jpeg.py --output cam-rx # or save every frame
```

From the OpenOCD console (or `-c` arguments):

```tcl
cam_stream 1        ;# encode every frame the encoder can take
cam_pattern 0       ;# camera image instead of the colour bars
cam_report          ;# counters, frame rate, receiver statistics
cam_stream 0
```

`cam_view.py` reassembles the datagrams with `recv_jpeg.py`'s parser, pipes complete frames into `ffplay` and
prints frame rate, frame size and incomplete frames once per second; `--save-every n` also stores every n-th frame.

### 1080p30

`hdl/test/host/cam/ov5640_modes.tcl` holds the 1080p mode, run on the 200 MHz bitstream:

```sh
openocd -c 'set cam_width 1920; set cam_height 1080' -f hdl/test/host/cam/bluejpeg_cam_jlink.tcl \
        -f hdl/test/host/cam/ov5640_modes.tcl -c 'cam_mode_1080p' -c 'cam_stream 1'
```

`cam_1080p30` follows the Linux `ov5640` driver (`drivers/media/i2c/ov5640.c`): the YUV boot table with its ISP
tuning (exposure, white balance, lens correction, colour matrix, gamma) runs first, then the driver's 1080p table
sets the full-size window and the 1920 × 1080 crop with exposure limits for VTS 1120, binning goes off and the
timing becomes HTS 2500, VTS 1120. The PLL comes from Digilent's Pcam 5C 1080p mode with the pre-divider adapted
to the 23.8 MHz MCLK: 667 Mb/s per lane (byte clock 83.3 MHz), 8-bit MIPI. Line sync packets stay off
(`0x4800 = 0x04`) and the receiver's LP settle time is 6 cycles: at this lane rate 2 to 10 cycles work and the reset
value 12 loses the long packets, while 111 Mb/s needs 10 to 60 (`cam_bringup` restores 12). An earlier mode built
from Digilent's RAW10 setup with only part of the ISP tuning gave a dark, green image.

## Results

PA200T, Vivado 2025.2, 2026-11-29.

| Bitstream | Setup slack | Hold slack | LUTs | Registers | BRAM tiles |
| --- | ---: | ---: | ---: | ---: | ---: |
| 125 MHz encoder | +0.403 ns | +0.033 ns | 13,213 | 13,007 | 36.5 |
| 200 MHz encoder | +0.006 ns | +0.056 ns | 14,218 | 14,450 | 39 |

| Mode | Bitstream | Frame rate | Encoded | Skipped | Bad | JPEG per frame |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 640 × 480 YUV422, 111 Mb/s | 125 MHz | 29.78 fps | all | 0 | 0 | 15 KB colour bars, 28 KB camera |
| 640 × 480 YUV422, 111 Mb/s | 200 MHz | 29.78 fps | all | 0 | 0 | 27 KB camera |
| 1920 × 1080 YUV422, 667 Mb/s | 125 MHz | 14.88 fps | every second frame | half | all (see below) | |
| 1920 × 1080 YUV422, 667 Mb/s | 200 MHz | 29.76 fps | all, 298 in 10 s | 0 | 0 | 70 KB colour bars, 230 to 240 KB camera |

All complete frames were received by `recv_jpeg.py` or `cam_view.py`, without missing packets. The 1080p run on the 125 MHz
encoder used the earlier converter at two pixels per three cycles: the encoder (41.7 Mpixel/s) stalled the
stream, the receiver's AXI4-Stream FIFO overflowed, frames arrived with 1077 instead of 1080 lines and the gate
completed each of them as bad. Without stalls the sensor delivers exactly 1080 lines of 1920 pixels.

With `cam_1080p30` the 1080p image has the colour and exposure of the VGA boot mode.

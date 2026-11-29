# Camera system

OV5640 camera on the PA200T's MIPI connector J4, encoded frame by frame and streamed as JPEG over UDP.
Board-independent logic is in `hdl/src/system_cam`, the board top with clocks, pins and constraints in
`hdl/src/fpga/pa200t_cam`. The CSI-2 receiver comes from [bluemipi](https://github.com/timksf/bluemipi), the SCCB
master and its boot sequencer from [bluei2c](https://github.com/timksf/bluei2c), the Xilinx primitives from
[bluetech](https://github.com/timksf/bluetech).

![Camera system](../assets/cam-system.drawio.svg)

The encoder, frame gate, UDP endpoint, receiver and, through the SCCB sequencer, the sensor are configured at run time
over JTAG. The [bus map](#bus-map-and-registers) lists the registers. The MDIO controller at `0x1000` is not drawn.

## Data path

- The sensor sends YUV422 as YUYV over two lanes at 111 Mb/s each (`0x4300 = 0x30`, data type 0x1E)
- The receiver delivers two bytes per beat on AXI4-Stream, so every beat is one pixel `{C, Y}` with Cb on even and
  Cr on odd columns. `tuser` marks the first pixel of a frame and `tlast` the last pixel of every line. This is the
  encoder's `SAMPLING_422_IN` input, so the system neither converts nor repacks pixels
- A frame start that finds the gate enabled and the encoder idle starts the encoder, and the gate passes exactly
  `FRMSZ` pixels of that frame. Frames that start while the encoder is still busy are skipped and counted. A
  line of the wrong length or an early frame start ends the pass, the rest of the frame is filled with black and
  the frame is counted as bad, so the encoder always finishes. Lines after the frame height are dropped. The
  camera stream is drained at all times, so the receiver never backs up
- JPEG datagrams leave on UDP port 5001 in the format of the [UDP system](udp-system.md), so `recv_jpeg.py`
  reassembles them

The camera does not wait. Every frame start finds the encoder either idle (frame encoded) or still busy with the
previous frame (frame skipped). Encoding every frame needs the encoder to finish a frame, including its last strip
and the JPEG tail, within the camera's vertical blanking.

### Other sensor formats

Tried on the board and not used, both need 1.5 times the lane rate of YUV422.

- RGB888 (`0x4300 = 0x20` to `0x25` with `0x501f = 0x01`) arrived with G and B only, B in two of the three bytes
- YUV444 (`0x4300 = 0x20` with `0x501f = 0x00`, data type 0x24) works. In one near-lossless capture Cb and Cr changed
  0.54 to 0.63 times as much within pixel pairs (2k, 2k + 1) as across them, Y 0.94 times. That is consistent with
  chroma from a 4:2:2 source but no proof, the capture passed an RGB to YCbCr conversion in the FPGA

## Build variants

| Top | Make options | Widest frame | Encoder | DCT | Pixel rate limit |
| --- | --- | ---: | --- | --- | --- |
| `mkPA200T_CAM_JPEG_Top` | `SYSTEM=cam` | 640 | 125 MHz system clock | 25 MHz | 62.5 Mpixel/s |
| `mkPA200T_CAM_JPEG_Top1080` | `SYSTEM=cam TOP_MODULE=mkPA200T_CAM_JPEG_Top1080` | 1920 | 200 MHz behind a clock crossing | 25 MHz | 100 Mpixel/s |

At 1080p30 the 125 MHz encoder has enough cycles per frame but not per line. With HTS 2500 and VTS 1120 the sensor
sends a line every 30.00 µs and puts the rest of the frame time into the blanking. The encoder needs 30.72 µs per line
(3,840 cycles) and falls 26 lines behind by the last strip, more than the tiler and the receiver FIFO hold. It takes a
clock of at least 128 MHz, buffering for the missing lines, or a sensor timing with longer lines and less blanking.

Sensor timings measured on 2026-11-30 with a trial image, the VGA top with a 1920 pixel wide encoder at 125 MHz. MCLK
and the encoder clock come from one PLL, so the rates do not drift against each other.

| VTS | HTS | Frame rate | Result |
| ---: | ---: | ---: | --- |
| 1120 | 2500 | 29.76 fps | every frame bad, the receiver FIFO drops 66 entries per frame |
| 1092 | 2564 | 29.76 fps | 1091 lines per frame and CRC errors from the sensor |
| 1093, 1094 | 2561, 2559 | 29.78 fps | no errors counted, but the sensor's colors are wrong |
| 1096 | 2560 | 29.70 fps | correct color bars, no errors in 4 s |
| 1100 | 2566 | 29.52 fps | all 1,772 frames received in 60 s, every color bar frame decoded identically, input never stalled |

The color errors show in no counter, so check the color bars after a timing change. The camera image was too dark to
judge exposure and color with these timings.

The board top builds the encoder and hands it to `mkCamJpegSystem`, which takes any `BlueJPEG_ifc`. The VGA top
keeps the tiler line buffers at 640 pixels, which shortens the build and leaves more timing margin. The system
clock (125 MHz) runs the RGMII endpoint, the receiver's control side, SCCB, the gate, the packetizer and the JTAG
register bus. MCLK is a PLL output forwarded through an ODDR.

The encoder's `start_frame` is ready while the encoder is idle and holds the request until the tables are ready,
so `busy` rises in the cycle after the call and callers need no retry.

## Bus map and registers

| Base | Size | Target |
| --- | --- | --- |
| `0x0000` | `0x1000` | SYS, the system registers in `CamJpegRegs.bsv` (module ID 4, version 1) |
| `0x1000` | `0x1000` | MDIO controller |
| `0x2000` | `0x1000` | ETH, the UDP/IP endpoint registers |
| `0x4000` | `0x2000` | JPEG, the encoder registers in [`registers.md`](registers.md) (module ID 1) |
| `0x8000` | `0x1000` | CAM with `CAM_ID` at 0x00, `CAM_CTRL.RESET_N` at 0x04, SCCB at 0x80 (bluei2c), CSI-2 receiver at 0x400 (bluemipi) |

| Offset | Register | Contents |
| --- | --- | --- |
| `0x00` | MIV | Module ID and version |
| `0x04` | CTRL | Bit 0 EN encodes frames while set, bit 1 SINGLE encodes the next frame and clears itself |
| `0x08` | STS | Bit 0 passing pixels, bit 1 filling a bad frame, bit 2 encoder busy |
| `0x0c` | FRMSZ | Width in bits 15:0, height in bits 31:16, 640 × 480 after reset, must match the encoder's `IMSZ` |
| `0x10` to `0x1c` | FRENC, FRSKIP, FRBAD, FRSENT | Encoded, skipped and bad frames, frames whose last packet was sent |
| `0x20` | PERIOD | Cycles between the last two encoded frame starts |
| `0x24`, `0x28` | INSTL, PKTS | Cycles of the last frame with a pixel waiting for the encoder, UDP packets of the last frame |

Camera frame and line counts come from the receiver (`RX_AXIS_FRAMES`, `RX_AXIS_FRAME_LINES` and its frame checks
against `RX_EXPECT`), JPEG bytes and encoding cycles from the encoder's `PERF2` and `PERF5`.

## Simulating and building

Run from the repository root inside `nix develop ./nix`.

```sh
make -C hdl sim RUN_TEST=TestCamJpegSystem        # YUYV camera model -> system -> UDP model
make -C hdl sim RUN_TEST=TestCamJpegSystemAsync   # the same with the encoder behind the clock crossing
make -C hdl bitstream SYSTEM=cam                  # VGA
make -C hdl bitstream SYSTEM=cam TOP_MODULE=mkPA200T_CAM_JPEG_Top1080
```

`TestCamJpegSystem` sends the 192 × 192 test image as YUYV payload. It checks that frames are not encoded while
disabled, that back-to-back frames are encoded or skipped with every encoded frame byte-identical to the C++
reference in 4:2:2, that a frame with a short line is completed and counted as bad, and `SINGLE`.

## Running on the board

The sensor boots from the sequencer ROM after configuration. The session script sets up the PHY, the UDP
endpoint, the encoder, the gate and the receiver's filter and frame checks and leaves OpenOCD running. Its
defaults are the point-to-point link with the host at 10.0.50.1 and the board at 10.0.50.2, and 640 × 480.

```sh
openocd -f hdl/test/host/udp/pa200t_load.tcl -c 'pld load 0 /path/to/image.bit' -c shutdown
nmcli con up fpga-p2p
openocd -f hdl/test/host/cam/bluejpeg_cam_jlink.tcl
python3 hdl/test/host/cam/cam_view.py                  # live view, inside nix develop ./nix (ffplay)
python3 hdl/test/host/udp/recv_jpeg.py --output cam-rx # or save every frame
```

On a LAN instead of the point-to-point link, set the addresses before the script, for example
`openocd -c 'set cam_local_ip 192.168.1.250; set cam_gateway 192.168.1.1; set cam_peer_ip 192.168.1.23' -f ...`.

From the OpenOCD console (or `-c` arguments):

```tcl
cam_stream 1        ;# encode every frame the encoder can take
cam_pattern 0       ;# camera image instead of the color bars
cam_report          ;# counters, frame rate, receiver statistics
cam_stream 0
```

`cam_view.py` reassembles the datagrams with `recv_jpeg.py`'s parser, pipes complete frames into `ffplay` and
prints frame rate, frame size and incomplete frames once per second, `--save-every n` also stores every n-th frame.

## Results

PA200T, Vivado 2025.2, VGA bitstream (`mkPA200T_CAM_JPEG_Top`), 2026-11-30. 12,658 LUTs, 12,605 registers, 20.5 BRAM
tiles, setup slack +0.403 ns (RGMII input pins, +0.478 ns for the next path), hold slack +0.020 ns.

| Mode | Frame rate | Encoded | Skipped | Bad |
| --- | ---: | ---: | ---: | ---: |
| 640 × 480 YUV422, 111 Mb/s | 29.78 fps | 297 in 10 s | 0 | 0 |

The host received all 404 frames of the run, about 12 KB each with the color bars. The receiver counted no CRC, ECC
or frame check errors and no drops, with `RX_EXPECT` at 480 lines of 1280 bytes. The color bars decode to the same
RGB values as with the 4:4:4 encoder before.

`mkPA200T_CAM_JPEG_Top1080` compiles and the sensor mode in `hdl/test/host/cam/ov5640_modes.tcl` ran with the 4:4:4
encoder earlier. Neither was run on the board with the 4:2:2 encoder.

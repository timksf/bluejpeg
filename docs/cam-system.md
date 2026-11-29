# Camera system

OV5640 camera on the PA200T's MIPI connector J4, encoded frame by frame and streamed as JPEG over UDP.
Board-independent logic is in `hdl/src/system_cam`, the board top with clocks, pins and constraints in
`hdl/src/fpga/pa200t_cam`. The CSI-2 receiver comes from [bluemipi](https://github.com/timksf/bluemipi), the SCCB
master and its boot sequencer from [bluei2c](https://github.com/timksf/bluei2c), the Xilinx primitives from
[bluetech](https://github.com/timksf/bluetech).

```text
OV5640 (J4) -> DphyRx7 -> CSI-2 receiver -> YUV444 unpack -> frame gate -> BlueJPEG -> UDP packetizer -> RGMII
  ^ MCLK 23.8 MHz, RESETB, SCCB (boot sequence from hdl/rom/ov5640.hex)
```

## Data path

- The sensor sends YUV444 over two lanes at 222 Mb/s each (`0x4300 = 0x20` with the ISP YUV path `0x501f = 0x00`,
  `0x3035 = 0x12`), three bytes Y, Cb, Cr per pixel in long packets of data type 0x24, so the FPGA does no colour
  conversion
- The receiver delivers two bytes per beat on AXI4-Stream, `tuser` on the first beat of a frame and `tlast` at the
  end of every line. The unpacker turns three beats into two pixels and drops bytes left over at a frame start or
  line end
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

### Sensor formats

The OV5640 formatter builds its 24-bit outputs from the ISP's 16-bit 4:2:2 stream, so YUV444 carries the chroma
detail of YUV422, as these board measurements show.

- RGB888 (`0x4300 = 0x2x` with `0x501f = 0x01`) is unusable. Every variant of the low nibble carries G and B, with
  B twice and no R
- YUV444 from a near-lossless capture (all quantization table entries 1, 268 KB per frame) of the camera image
  shows the 4:2:2 origin. Within pixel pairs (2k, 2k + 1) Cb and Cr change 0.54 to 0.63 times as much as across
  pairs, Y 0.94 times
- The low nibble of `0x4300` picks the byte order, 0x20 Y Cb Cr, 0x22 Cb Y Cr, 0x24 Cb Cr Y

YUV444 needs 1.5 times the lane rate of YUV422. VGA at 30 fps fills half of two 222 Mb/s lanes. 1080p at 30 fps
would need about 1 Gb/s per lane, more than the receiver was verified at (672 Mb/s), so a 1080p mode runs at a
lower frame rate and is not written yet.

## Build variants

| Top | Make options | Widest frame | Encoder | DCT | Pixel rate limit |
| --- | --- | ---: | --- | --- | --- |
| `mkPA200T_CAM_JPEG_Top` | `SYSTEM=cam` | 640 | 125 MHz system clock | 25 MHz | 41.7 Mpixel/s |
| `mkPA200T_CAM_JPEG_Top1080` | `SYSTEM=cam TOP_MODULE=mkPA200T_CAM_JPEG_Top1080` | 1920 | 200 MHz behind a clock crossing | 25 MHz | 66.7 Mpixel/s |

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
| `0x4000` | `0x2000` | JPEG, the encoder registers listed in the top-level README (module ID 1) |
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
make -C hdl sim RUN_TEST=TestCamJpegSystem        # YUV444 camera model -> system -> UDP model
make -C hdl sim RUN_TEST=TestCamJpegSystemAsync   # the same with the encoder behind the clock crossing
make -C hdl bitstream SYSTEM=cam                  # VGA
make -C hdl bitstream SYSTEM=cam TOP_MODULE=mkPA200T_CAM_JPEG_Top1080
```

`TestCamJpegSystem` sends the 192 × 192 test image as YUV444 payload. It checks that frames are not encoded while
disabled, that back-to-back frames are encoded or skipped with every encoded frame byte-identical to the C++
reference on the same pixels, that a frame with a short line is completed and counted as bad, and `SINGLE`.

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
cam_pattern 0       ;# camera image instead of the colour bars
cam_report          ;# counters, frame rate, receiver statistics
cam_stream 0
```

`cam_view.py` reassembles the datagrams with `recv_jpeg.py`'s parser, pipes complete frames into `ffplay` and
prints frame rate, frame size and incomplete frames once per second, `--save-every n` also stores every n-th frame.

## Results

PA200T, Vivado 2025.2, VGA bitstream (`mkPA200T_CAM_JPEG_Top`), 2026-11-29. Setup slack +0.403 ns, hold slack
+0.058 ns, 12,823 LUTs, 12,759 registers.

| Mode | Frame rate | Encoded | Skipped | Bad | JPEG per frame |
| --- | ---: | ---: | ---: | ---: | ---: |
| 640 × 480 YUV444, 222 Mb/s, colour bars | 29.78 fps | 297 in 10 s | 0 | 0 | 16.7 KB |

In 13 s the host received 387 complete frames and no incomplete ones. The receiver counted no CRC, ECC or frame
check errors with `RX_EXPECT` at 480 lines of 1920 bytes. The colour bars decode to the same RGB values as the
earlier YUV422 path. The 1080p bitstream builds in bsc but was not run on the board after the switch to YUV444.

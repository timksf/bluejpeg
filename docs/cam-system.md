# Camera system

OV5640 camera on the PA200T's MIPI connector J4, encoded frame by frame and streamed as JPEG over UDP.
The [KV260 camera system](cam-kv260.md) uses the same gate and encoder. Board-independent logic is in
`hdl/src/system_cam`, the board top with clocks, pins and constraints in `hdl/src/fpga/pa200t_cam`. The CSI-2 receiver
comes from [bluemipi](https://github.com/timksf/bluemipi), the SCCB master and its boot sequencer from
[bluei2c](https://github.com/timksf/bluei2c), the Xilinx primitives from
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
- JPEG datagrams leave on UDP port 5001, `recv_jpeg.py` reassembles them

The camera does not wait. Every frame start finds the encoder either idle (frame encoded) or still busy with the
previous frame (frame skipped). Encoding every frame needs the encoder to finish a frame, including its last strip
and the JPEG tail, within the camera's vertical blanking.

### JPEG datagrams

Each datagram carries an eight-byte header and 1 to 1024 JPEG bytes. The packetizer stores one datagram and collects the
next while it sends.

| Byte | Field |
| --- | --- |
| 0 | Magic `0x4A` |
| 1 | Flags, bit 0 marks the last packet of a frame |
| 2 and 3 | Frame number, big-endian, wraps |
| 4 and 5 | Sequence number within the frame, big-endian, starting at 0 |
| 6 and 7 | JPEG payload length, big-endian |

### Other sensor formats

Tried on the board and not used, both need 1.5 times the lane rate of YUV422.

- RGB888 (`0x4300 = 0x20` to `0x25` with `0x501f = 0x01`) arrived with G and B only, B in two of the three bytes
- YUV444 (`0x4300 = 0x20` with `0x501f = 0x00`, data type 0x24) works. In one near-lossless capture Cb and Cr changed
  0.54 to 0.63 times as much within pixel pairs (2k, 2k + 1) as across them, Y 0.94 times. That is consistent with
  chroma from a 4:2:2 source but no proof, the capture passed an RGB to YCbCr conversion in the FPGA

## Clocks

| Clock | Frequency | Contents |
| --- | ---: | --- |
| Byte clock | lane rate / 8 | Receiver up to its first FIFO, from the sensor |
| System | 125 MHz | Receiver control side, gate, packetizer, RGMII endpoint, SCCB, JTAG register bus |
| Encoder | 200 MHz | `mkBlueJPEG` behind `mkBlueJPEGClockCrossing`, frames up to 1920 pixels wide |
| DCT | 25 MHz | DCT behind gearboxes to the encoder clock |

At 1080p30 (667 Mb/s per lane) the sensor sends 64 Mpixel/s over its active lines and 83 Mpixel/s in bursts. The encoder
takes 100 Mpixel/s in 4:2:2, so it needs neither the blanking nor a FIFO to keep up. At 125 MHz, 62.5 Mpixel/s, every
frame of this timing overflowed the receiver FIFO.

The sensor runs with HTS 2500 and VTS 1120. With HTS near 2560, VTS 1096 and 1100 gave correct color bars, 1093 and 1094
wrong colors that no counter showed, and 1092 lost lines. Check the color bars after a timing change.
MCLK is a PLL output forwarded through an ODDR.

The encoder's `start_frame` is ready while the encoder is idle and holds the request until the tables are ready,
so `busy` rises in the cycle after the call and callers need no retry.

## Bus map and registers

| Base | Size | Target |
| --- | --- | --- |
| `0x0000` | `0x1000` | SYS, the system registers in `CamJpegRegs.bsv` (module ID 4, version 2) |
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
| `0x2c` | FRIN | Frame starts that reached the gate, FRENC + FRSKIP while enabled |

Camera frame and line counts come from the receiver (`RX_AXIS_FRAMES`, `RX_AXIS_FRAME_LINES` and its frame checks
against `RX_EXPECT`), JPEG bytes and encoding cycles from the encoder's `PERF2` and `PERF5`.

## Simulating and building

Run from the repository root inside `nix develop ./nix`.

```sh
make -C hdl sim RUN_TEST=TestCamJpegSystem        # YUYV camera model -> system -> UDP model
make -C hdl sim RUN_TEST=TestCamJpegSystemAsync   # the same with the encoder behind the clock crossing
make -C hdl sim RUN_TEST=TbUdpPacketizer          # packet lengths, stalls, overlap
python3 -m unittest discover -s hdl/test/host/cam -p 'test_*.py'
git -C dep/BSVTools apply ../../hdl/patches/bsvtools-vivado-exit.patch   # once, Vivado failures stop the build
make -C hdl bitstream SYSTEM=cam
```

`TestCamJpegSystem` sends the 192 × 192 test image as YUYV payload. It checks that frames are not encoded while
disabled, that back-to-back frames are encoded or skipped with every encoded frame byte-identical to the C++
reference in 4:2:2, that a frame with a short line or cut short by the next frame start is completed and counted as bad, that every frame
start is counted, and `SINGLE`.

## Running on the board

The sensor boots from the sequencer ROM after configuration. The session script sets up the PHY, the UDP
endpoint, the encoder, the gate and the receiver's filter and frame checks and leaves OpenOCD running. Its
defaults are the point-to-point link with the host at 10.0.50.1 and the board at 10.0.50.2, and 640 × 480.

```sh
openocd -f hdl/test/host/pa200t_load.tcl -c 'pld load 0 /path/to/image.bit' -c shutdown
nmcli con up fpga-p2p
openocd -f hdl/test/host/cam/bluejpeg_cam_jlink.tcl
python3 hdl/test/host/cam/cam_view.py                  # live view, inside nix develop ./nix (ffplay)
python3 hdl/test/host/cam/recv_jpeg.py --output cam-rx # or save every frame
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

PA200T, Vivado 2025.2, 2026-11-30. 13,373 LUTs, 14,089 registers, 31 BRAM tiles, setup slack +0.024 ns (gearbox from the
DCT into the quantizer), hold slack +0.019 ns.

| Mode | Frame rate | Encoded | Skipped | Bad |
| --- | ---: | ---: | ---: | ---: |
| 640 × 480, 111 Mb/s | 29.78 fps | 1,192 in 40 s | 0 | 0 |
| 1920 × 1080, 667 Mb/s | 29.76 fps | 1,786 in 60 s | 0 | 0 |

Half of each run was color bars and half the camera image. The host received and decoded every frame, all color bar
frames of a run were identical and showed the expected colors. The receiver counted no CRC, ECC or frame check errors
and no drops, and the encoder input never stalled.

The sensor reduces saturation as its gain rises, also for the color bars. Compare bars at the same gain
(`0x350a`, `0x350b`), Cb of the yellow bar went from 1 at gain 1 to 47 at the maximum.

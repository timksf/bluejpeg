# Camera system on the KV260

Raspberry Pi Camera v2 (IMX219) on connector J9 of a Kria KV260, encoded in grayscale at the sensor's full frame rate.
It reuses the frame gate, registers and encoder of the [PA200T camera system](cam-system.md). Sources are in
`hdl/src/system_cam` and `hdl/src/fpga/kv260_cam`.

| Stage | Module | Output |
| --- | --- | --- |
| D-PHY and CSI-2 receiver | `mkDphyRxUsp`, `csi2_rx_block` (bluemipi) | RAW8, two Bayer pixels per 16-bit beat |
| Bayer to gray | `mkBayerGray` | One gray pixel per 2 × 2 cell, 1640 × 1232 |
| Frame gate and encoder | `mkCamJpegSystem`, `mkBlueJPEG` with `en_chroma` off | JPEG bytes |
| Frame memory | `mkJpegFrameMem` | The last captured JPEG, up to 256 KB |

The whole design runs on 125 MHz, one sample per pixel leaves the encoder at about a third of its rate. The gray value is
the mean of the four Bayer values of a cell, without white balance or gamma, so images look darker than from a camera
with an ISP.

## Processing system

The design holds no configuration of the PS. The boot firmware has set up the PS and its PL clock 0 (100 MHz), and
`ps8_pl_clk` (bluetech) instantiates the bare `PS8` for that clock. Linux runs on while the PL is loaded over JTAG. Its
clocks have to stay on, for example with `clk_ignore_unused`.

## Registers and bus

The registers are on the JTAG user chain USER4 through BlueJ's AXI4-Lite bridge.

| Base | Size | Target |
| --- | --- | --- |
| `0x00000` | `0x1000` | SYS, `CamJpegRegs.bsv`, see [cam-system.md](cam-system.md) |
| `0x04000` | `0x2000` | JPEG, the [encoder registers](registers.md) |
| `0x08000` | `0x1000` | CAM with `CAM_ID` at 0x00, `CAM_CTRL.ENABLE` at 0x04, I2C at 0x80 (bluei2c), CSI-2 receiver at 0x400 (bluemipi) |
| `0x80000` | `0x80000` | FRAME, the captured JPEG |

| Offset in FRAME | Register | Contents |
| --- | --- | --- |
| `0x00` | CTRL | Bit 0 ARM captures the next frame that starts and clears itself |
| `0x04` | STS | Bit 0 DONE, bit 1 BUSY |
| `0x08` | SIZE | JPEG bytes, more than 262144 means it did not fit |
| `0x40000` | JPEG | JPEG bytes, the first one in bits 7:0 of the first word |

The camera sits behind an I2C switch at 0x74 on channel 2. Its enable is package pin F11. The sensor's data type is RAW8
(0x2A).

## Building and running

```sh
make -C hdl sim RUN_TEST=TestBayerGray            # gray values, frame and line marks, stalls
make -C hdl sim RUN_TEST=TestCamJpegSystemGray    # Bayer camera -> system -> frame memory
make -C hdl bitstream SYSTEM=kv260
```

`TestCamJpegSystemGray` compares the captured JPEG with that of a second gray encoder fed with the image directly. There
is no C++ reference for grayscale.

Load the bitstream from `xsdb` with `targets -set -filter {name =~ "PL"}` and `fpga -f`, then run the camera.

```tcl
source hdl/test/host/kv260/imx219.tcl
cam_start             ;# sensor, receiver, gate and encoder
cam_report
cam_snapshot shot.jpg
imx_exposure 2500 232 ;# lines, analog gain 256 / (256 - gain)
cam_stop
```

## Results

XCK26-2LV, Vivado 2025.2, 2026-11-30. 9,904 LUTs, 8,524 registers, 83 BRAM tiles, of which about 57 are the frame memory,
setup slack +1.591 ns, hold slack +0.010 ns.

| Test | Result |
| --- | --- |
| 912 Mb/s per lane, color bars, 180 s | 3,758 frames at 20.88 fps, all encoded, none skipped or bad |
| Receiver in that run | 9.27 million lines, no CRC, ECC, lane timeout or frame check errors, no drops |
| Encoder input | Never stalled |
| Color bar levels | 255, 192, 128, 64 and 0, the 2 × 2 means of the sensor's bars |

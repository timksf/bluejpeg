# Chroma sampling

`BlueJPEGCfg_t.sampling` (`Sampling_t` in `hdl/src/encoder/Types.bsv`) selects the chroma sampling of an encoder
build. 4:2:2 uses 16 × 8 MCUs with two Y data units followed by one Cb and one Cr data unit, so a pixel takes two
component samples instead of three.

| `sampling` | Pixels on `s_axis` | JPEG | Line buffer per pixel |
| --- | --- | --- | ---: |
| `SAMPLING_444` | `{Y, Cb, Cr}` | 4:4:4 | 24 bits |
| `SAMPLING_422_IN` | `{C, Y}` in bits 15:0, already 4:2:2 | 4:2:2 | 16 bits |
| `SAMPLING_422` | `{Y, Cb, Cr}`, chroma pairs averaged in front of the tiler | 4:2:2 | 16 bits |
| `SAMPLING_RUNTIME` | `{Y, Cb, Cr}`, `CTRL.S422` picks 4:4:4 or averaged 4:2:2 per frame | either | 24 bits |

- `SAMPLING_422_IN` takes `YC_t` pixels with Y in the first byte and C as Cb on even and Cr on odd columns, the
  byte order of YUYV
- The averaging modes average the chroma of each horizontal pixel pair with rounding half up. This samples chroma
  between the two pixels as JFIF expects and matches the C++ reference
- The sampling of a runtime build is latched when a frame starts. `STS.SMP` reports the build's sampling
- 4:2:2 frames need a width that is a multiple of 16
- Anything but `SAMPLING_444` needs `en_tiler` and `en_chroma`

## Structure

`hdl/src/encoder/DUSource.bsv` turns raster pixels into data unit samples. All variants tile through
`mkImageTilingEngine` with 8 × 8 blocks, which in 4:2:2 are the left and right halves of an MCU.
`mkDUDispatcher422` passes the luma samples through and sorts the chroma samples into one 128 entry LUTRAM, which
drains as the Cb and Cr data units. `mkChromaPairAverage` in `ChromaSubsample.bsv` averages the pairs at one pixel
per cycle, `mkChromaPassThrough` takes pixels that are already 4:2:2.

## Resources

Out-of-context, routed, 1920 maximum width, main clock 200 MHz and DCT clock 25 MHz, Vivado 2025.2.

| Top | `sampling` | Slice LUTs | of which memory | Flip-flops | BRAM tiles | DSP48E1 | Setup slack |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `mkBlueJPEGTop_1920_12` | `SAMPLING_444` | 5,595 | 908 | 4,345 | 25 | 11 | +0.068 ns |
| `mkBlueJPEGTop_1920_12_422_in` | `SAMPLING_422_IN` | 5,529 | 904 | 4,261 | 17 | 11 | +0.214 ns |
| `mkBlueJPEGTop_1920_12_422` | `SAMPLING_422` | 5,547 | 904 | 4,337 | 17 | 11 | +0.203 ns |
| `mkBlueJPEGTop_1920_12_runtime` | `SAMPLING_RUNTIME` | 5,776 | 932 | 4,524 | 25 | 11 | +0.138 ns |

```sh
make -C hdl bitstream SYNTH=ooc TOP_MODULE=mkBlueJPEGTop_1920_12_422     # or _422_in, _runtime
```

## Throughput

Simulation, 1920 × 1080, non-stalling sink, DCT at one eighth of the main clock, main clock cycles.

| Sampling | Frame cycles (`PERF5`) | Pixels per cycle | Share of the limit |
| --- | ---: | ---: | ---: |
| 4:4:4 | 6,236,760 | 0.33248 | 99.74 % of 1/3 |
| 4:2:2, any of the three modes | 4,163,169 | 0.49808 | 99.62 % of 1/2 |

## Tests

```sh
make -C hdl sim RUN_TEST=TestJPEGBitAccuracy422                          # averaged 4:2:2 against the C++ reference
make -C hdl sim RUN_TEST=TestJPEGBitAccuracy422In                        # 4:2:2 input
make -C hdl sim RUN_TEST=TestJPEGBitAccuracyRuntime                      # 4:2:2, 4:4:4 and 4:2:2 frames in a row
make -C hdl sim RUN_TEST=TbEncoderThroughput422Div8 TEST_1080P=1         # 1080p throughput budget and byte check
```

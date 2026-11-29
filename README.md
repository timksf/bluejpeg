# BlueJPEG

Baseline JPEG encoder in Bluespec SystemVerilog. It takes YCbCr pixels over AXI4-Stream, is configured over
AXI4-Lite and emits a complete JFIF file. Output is byte-identical to the C++ reference encoder in `sw/`.

- YCbCr 4:4:4, 4:2:2 or grayscale, 8-bit samples, image size set at runtime up to the configured width
- Quantization and Huffman tables programmable at runtime, Huffman codes generated on chip
- One component sample per cycle (three per 4:4:4 pixel, two per 4:2:2 pixel), 99.7 % of that rate at 1080p
- DCT in its own clock domain, 1920 × 1080 at 31.9 frames per second on an Artix-7 with the encoder at 200 MHz

![BlueJPEG top-level pipeline](assets/toplevel.svg)

The tiler buffers eight raster lines and reads them out as 8 × 8 blocks. The blocks' Y, Cb and Cr data units
share one lane with DCT, quantization and zigzag, followed by run-length and Huffman coding, byte stuffing and the
JFIF headers. All stages are elastic, so output back-pressure reaches the pixel input. Full description in
[`assets/architecture/bluejpeg-architecture.pdf`](assets/architecture/bluejpeg-architecture.pdf).

## Configuration

`mkBlueJPEG` takes a `BlueJPEGCfg_t` (`hdl/src/encoder/BlueJPEG.bsv`).

| Parameter | Effect | Typical values |
| --- | --- | --- |
| `max_img_width` | Maximum image width, sizes the tiler line buffer, which dominates BRAM use | 720, 1920, 2560 |
| `dct_scale` | Fixed-point width inside the DCT | 12, 14, 16 |
| `quant_scale` | Fixed-point width of the quantizer arithmetic and the scaled tables | 12, 14, 16 |
| `pixel_width` | Input sample width | 8 |
| `en_chroma` | Builds the colour path, grayscale-only when disabled | `True`, `False` |
| `sampling` | Chroma sampling, see [`docs/chroma-sampling.md`](docs/chroma-sampling.md) | `SAMPLING_444` |
| `en_tiler` | Builds the tiler, without it the input must arrive in 8 × 8 block order | `True`, `False` |
| `double_buffer_tiler` | Doubles the line buffer to accept a strip while the last one drains | `True`, `False` |
| `shallow_dct` | Two register stages per DCT pass instead of seven, for a DCT clock well below the main clock | `True`, `False` |
| `slow_clock`, `slow_reset` | Clock and reset of the DCT, which may be the main clock | |

```bsv
BlueJPEGCfg_t#(1920, 12, 12, 8) cfg = BlueJPEGCfg_t {
    slow_clock:          clk_dct,
    slow_reset:          rst_dct,
    _prx_miw:            ?,
    _prx_dsc:            ?,
    _prx_qsc:            ?,
    _prx_pixw:           ?,
    en_tiler:            True,
    double_buffer_tiler: True,
    en_chroma:           True,
    sampling:            SAMPLING_444,
    shallow_dct:         False
};
BlueJPEG_ifc i_enc <- mkBlueJPEG(cfg);
```

`hdl/src/synth/SynthTest.bsv` has ready-made synthesizable tops such as `mkBlueJPEGTop_1920_12`.

## Integration

| Port | Direction | Description |
| --- | --- | --- |
| `s_axis` | in | AXI4-Stream with 24-bit pixels `{Y, Cb, Cr}` in raster order, with `SAMPLING_422_IN` `{C, Y}` in bits 15:0 |
| `m_axis` | out | AXI4-Stream with 8-bit JPEG bytes, `tlast` marks the final byte of the file |
| `s_axi_cfg_rd`, `s_axi_cfg_wr` | in | AXI4-Lite register map with 32-bit data, see [`docs/registers.md`](docs/registers.md) |
| `irq` | out | High while an enabled interrupt is pending |
| `busy` | out | High while a frame is encoded |

1. Wait for `STS.RDY`, set after reset once the default tables (ITU-T T.81 Annex K) and Huffman codes are loaded
2. Write `IMSZ`, enable interrupts in `IRQE` and set `CTRL.START`
3. Send width × height pixels on `s_axis` and receive the JFIF file on `m_axis`
4. `IRQP.DONE` marks the end of the frame (write 1 to clear). An invalid size raises `IRQP.INV`

Tables can be rewritten between frames. After changing a Huffman table, regenerate its codes through `CGEN`.
`PERF0` to `PERF6` report statistics of the last frame.

## Resources

`mkBlueJPEGTop_1920_12` out of context on an `xc7a200tfbg484-2` (Vivado 2025.2), main clock 200 MHz, DCT clock
25 MHz, uses 5,550 LUTs (906 as memory), 4,323 flip-flops, 25 BRAM tiles and 11 DSP48E1. The tiler line buffer
takes 24 of the BRAM tiles. Cycle counts are in [`docs/throughput-cycles.md`](docs/throughput-cycles.md).

## Limitations

- Baseline sequential JPEG only, no restart markers, progressive or arithmetic coding
- Width and height are multiples of 8, the width a multiple of 16 in 4:2:2
- No 4:2:0

## Building and testing

Run inside `nix develop ./nix` from the repository root. Vivado is needed for synthesis.

```sh
make -C hdl sim RUN_TEST=TestJPEGBitAccuracy                      # JPEG bytes compared with the C++ reference
make -C hdl sim RUN_TEST=TbEncoderThroughput UDP_TEST_1080P=1     # 1080p throughput and byte check
make -C hdl bitstream SYNTH=ooc TOP_MODULE=mkBlueJPEGTop_1920_12  # out-of-context implementation
```

Tests are in `hdl/test`, each builds in `hdl/build/<RUN_TEST>` and fails when its output contains `ERROR`. The
encoder sources are in `hdl/src/encoder`, the example systems around it and their notes in `hdl/src/system*` and
`docs/`.

## License

MIT, see [`LICENSE`](LICENSE). Submodules under `dep/` carry their own licences.

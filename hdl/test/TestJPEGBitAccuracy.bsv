package TestJPEGBitAccuracy;

import StmtFSM :: *;
import GetPut :: *;
import Connectable :: *;
import Clocks :: *;
import BlueAXI :: *;
import BlueCSRCore :: *;
import BlueCSRTb :: *;

import BlueJPEGTestHelper :: *;
import BDPI :: *;
import Types :: *;
import PrintUtil :: *;
import TestHelper :: *;
import BlueJPEG :: *;
import BlueJPEGRegs :: *;
import RGB2YCbCr :: *;

String input_image_path = `ASSETS_DIR + "/sample_192x192.bmp";

typedef 192 InputWidth;
typedef 192 InputHeight;

typedef 32 WordWidth;

typedef 2560 MaxImgWidth;
typedef 12   DCTScale;
typedef 12   QuantScale;
typedef 8    PixelWidth;

module [Module] mkTestJPEGBitAccuracy(TestHandler_ifc);

    function print_s  = print_mod_pre_color_t_s;
    function print_fmt = print_mod_pre_color_t_f;

    let t1 <- mkTestCase(SAMPLING_444);

    Stmt s = seq
        t1.go();
        while(!t1.done()) action endaction
    endseq;

    FSM i_fsm_test <- mkFSM(s);

    method Action go();
        i_fsm_test.start();
    endmethod

    method Bool done();
        return i_fsm_test.done();
    endmethod

endmodule

/*
 * One frame per sampling, compared with the C++ reference. SAMPLING_422_IN receives the pair averages of Cb and Cr
 * as the reference computes them, the other samplings receive 4:4:4 pixels. SAMPLING_RUNTIME encodes 4:2:2, 4:4:4
 * and 4:2:2 frames in a row, switched with CTRL.S422.
 */
module [Module] mkTestCase#(Sampling_t sampling)(TestHandler_ifc)
    provisos(
        NumAlias#(n_pixels, TMul#(InputWidth, InputHeight)),
        NumAlias#(ram_words, 'd3_000_000)
    );

    function print_s  = print_mod_pre_color_t_s;
    function print_fmt = print_mod_pre_color_t_f;

    //clocks
    let cur_clk <- exposeCurrentClock;
    let cur_rst <- exposeCurrentReset;

    //DUT: BlueJPEG
    BlueJPEGCfg_t#(MaxImgWidth, DCTScale, QuantScale, PixelWidth) jpeg_cfg =
        BlueJPEGCfg_t {
            slow_clock          : cur_clk,
            slow_reset          : cur_rst,
            _prx_miw            : ?,
            _prx_dsc            : ?,
            _prx_qsc            : ?,
            _prx_pixw           : ?,
            en_tiler            : True,
            double_buffer_tiler : False,
            en_chroma           : True,
            sampling            : sampling,
            shallow_dct         : False
        };
    BlueJPEG_ifc dut <- mkBlueJPEG(jpeg_cfg);
    let csr_defs <- build_blue_csr_tb_lookup(blue_jpeg_csrs);

    //AXI-Lite master for DUT configuration
    AXI4_Lite_Master_Rd#(32, 32) i_cfg_rd <- mkAXI4_Lite_Master_Rd(1);
    AXI4_Lite_Master_Wr#(32, 32) i_cfg_wr <- mkAXI4_Lite_Master_Wr(16);
    let i_cfg_acc <- mkBlueCSRTbAccessorAXI4Lite(csr_defs, i_cfg_rd, i_cfg_wr);

    //AXI-Stream: pixel input (24-bit)
    AXI4_Stream_Wr#(24, 0) i_axis_tx <- mkAXI4_Stream_Wr(128);

    //AXI-Stream: JPEG byte output (8-bit)
    AXI4_Stream_Rd#(8, 0) i_axis_out <- mkAXI4_Stream_Rd(128);

    //connections
    mkConnection(i_axis_tx.fab,       dut.s_axis);
    mkConnection(dut.m_axis,        i_axis_out.fab);
    mkConnection(dut.s_axi_cfg_rd, i_cfg_rd.fab);
    mkConnection(dut.s_axi_cfg_wr, i_cfg_wr.fab);

    //state
    Reg#(UInt#(64)) rg_ram_ptr      <- mkRegU;
    Reg#(UInt#(64)) rg_img_load_ptr <- mkRegU;
    Reg#(Bit#(32))  rg_axil_rsp     <- mkRegU;
    Reg#(Bool)      rg_finished     <- mkReg(False);
    Reg#(UInt#(32)) rg_out_count    <- mkReg(0);
    Reg#(UInt#(32)) rg_pixel_idx    <- mkReg(0);
    Reg#(UInt#(32)) rg_ref_bytes    <- mkReg(0);
    Reg#(YC_t)      rg_odd_pixel    <- mkRegU;

    //SimRAM layout (word-addressed):
    //[0 .. n_pixels-1]                     : input image pixels
    //[n_pixels .. n_pixels+500_000-1]      : HW output bytes (one byte per word)
    //[n_pixels+500_000 .. ]                : SW reference bytes (one byte per word)
    UInt#(64) hw_out_base  = fromInteger(valueOf(n_pixels));
    UInt#(64) ref_out_base = fromInteger(valueOf(n_pixels)) + 500000;

    //sub-FSMs

    function ActionValue#(YCbCr_t) read_ycbcr(UInt#(32) idx);
        actionvalue
            let      word <- read_word_SimRAM(rg_ram_ptr, extend(idx));
            Bit#(24) rgb  = truncate(pack(word));
            Bit#(32) ycc  = rgb2ycbcr_ref(unpack(rgb[23:16]), unpack(rgb[15:8]), unpack(rgb[7:0]));
            return unpack(ycc[23:0]);
        endactionvalue
    endfunction

    function UInt#(8) average(UInt#(8) a, UInt#(8) b) = truncate((zeroExtend(a) + zeroExtend(b) + UInt#(9)'(1)) >> 1);

    //feed pixels from SimRAM into DUT via AXI stream, 4:2:2 input sends { Y0, Cb } and { Y1, Cr } per pixel pair
    Stmt feed_pixels = seq
        rg_pixel_idx <= 0;
        while(rg_pixel_idx < fromInteger(valueOf(n_pixels))) action
            Bit#(24) data = 0;
            if(sampling != SAMPLING_422_IN) begin
                let p <- read_ycbcr(rg_pixel_idx);
                data = pack(p);
            end else if(pack(rg_pixel_idx)[0] == 0) begin
                let p0 <- read_ycbcr(rg_pixel_idx);
                let p1 <- read_ycbcr(rg_pixel_idx + 1);
                data = zeroExtend(pack(YC_t { y: p0.y, c: average(p0.cb, p1.cb) }));
                rg_odd_pixel <= YC_t { y: p1.y, c: average(p0.cr, p1.cr) };
            end else begin
                data = zeroExtend(pack(rg_odd_pixel));
            end
            let is_last = (rg_pixel_idx == fromInteger(valueOf(n_pixels) - 1));
            i_axis_tx.pkg.put(AXI4_Stream_Pkg {
                data: data,
                user: ?,
                keep: unpack(-1),
                dest: 0,
                id: 0,
                last: is_last
            });
            rg_pixel_idx <= rg_pixel_idx + 1;
        endaction
    endseq;

    //collect JPEG output bytes into SimRAM (HW output region)
    Stmt collect_output = seq
        while(!rg_finished) action
            let pkg <- i_axis_out.pkg.get();
            Bit#(8) b = pkg.data;
            write_word_SimRAM(rg_ram_ptr,
                hw_out_base + extend(rg_out_count),
                unpack(extend(b)));
            rg_out_count <= rg_out_count + 1;
            if(pkg.last) begin
                print_fmt($format("HW: received TLAST, total bytes: %0d", rg_out_count + 1), GREEN);
                rg_finished <= True;
            end
        endaction
    endseq;

    //poll STATUS register for done bit

    //wait for default table init

    //comparison state
    Reg#(UInt#(32)) rg_cmp_idx  <- mkReg(0);
    Reg#(UInt#(32)) rg_mismatch <- mkReg(0);
    Reg#(Bool)      rg_cmp_pass <- mkReg(True);

    function Stmt encode_frame(Bool frame_422);
        return seq
            rg_out_count <= 0;
            rg_finished  <= False;
            rg_mismatch  <= 0;

            //the frame's chroma sampling, 0 is 4:4:4 and 1 is 4:2:2
            action
                let n <- jpeg_encode_ref(input_image_path, frame_422 ? 1 : 0, rg_ram_ptr, ref_out_base);
                rg_ref_bytes <= n;
            endaction
            print_fmt($format("SW reference: %0d bytes, %s", rg_ref_bytes, frame_422 ? "4:2:2" : "4:4:4"), GREEN);

            action
                let start_bit <- i_cfg_acc.field_bit("CTRL", "START");
                let s422_bit  <- i_cfg_acc.field_bit("CTRL", "S422");
                i_cfg_acc.write_reg_req("CTRL", (1 << start_bit) | (frame_422 ? 1 << s422_bit : 0));
            endaction
            bjpeg_expect_wr_ok(i_cfg_acc);

            par
                feed_pixels;
                collect_output;
                bjpeg_poll_done(i_cfg_acc, rg_axil_rsp);
            endpar

            if(rg_out_count != rg_ref_bytes) seq
                print_fmt($format("ERROR: byte count mismatch: HW=%0d, SW=%0d", rg_out_count, rg_ref_bytes), RED);
                rg_cmp_pass <= False;
            endseq

            //byte-by-byte comparison (use min of both counts)
            rg_cmp_idx <= 0;
            while(rg_cmp_idx < rg_out_count && rg_cmp_idx < rg_ref_bytes) seq
                action
                    let hw_word  <- read_word_SimRAM(rg_ram_ptr, hw_out_base  + extend(rg_cmp_idx));
                    let ref_word <- read_word_SimRAM(rg_ram_ptr, ref_out_base + extend(rg_cmp_idx));
                    Bit#(8) hw_byte  = truncate(pack(hw_word));
                    Bit#(8) ref_byte = truncate(pack(ref_word));
                    if(hw_byte != ref_byte) begin
                        if(rg_mismatch < 10)
                            print_fmt($format("MISMATCH at byte %0d: HW=0x%02x, SW=0x%02x", rg_cmp_idx, hw_byte, ref_byte), RED);
                        rg_mismatch <= rg_mismatch + 1;
                        rg_cmp_pass <= False;
                    end
                    rg_cmp_idx <= rg_cmp_idx + 1;
                endaction
            endseq
            print_fmt($format("Frame compared: %0d bytes, %0d mismatches", rg_out_count, rg_mismatch), rg_mismatch == 0 ? GREEN : RED);
        endseq;
    endfunction

    //main test sequence

    Stmt main = seq
        rg_axil_rsp <= 0;
        rg_cmp_pass <= True;

        print_fmt($format("=== TestJPEGBitAccuracy start, ") + fshow(sampling) + $format(" ==="), GREEN);

        action
            let ram <- create_SimRAM(fromInteger(valueOf(ram_words)), fromInteger(valueof(TDiv#(WordWidth, 8))));
            rg_ram_ptr <= ram;
        endaction
        action
            let img <- create_ImageLoader(input_image_path);
            rg_img_load_ptr <= img;
        endaction
        write_to_mem_interleaved_ImageLoader(rg_img_load_ptr, rg_ram_ptr, 0);

        bjpeg_wait_tables_ready(i_cfg_acc, rg_axil_rsp);
        bjpeg_trigger_codegen(i_cfg_acc, rg_axil_rsp, 0);  //DC_Luma
        bjpeg_trigger_codegen(i_cfg_acc, rg_axil_rsp, 1);  //DC_Chroma
        bjpeg_trigger_codegen(i_cfg_acc, rg_axil_rsp, 2);  //AC_Luma
        bjpeg_trigger_codegen(i_cfg_acc, rg_axil_rsp, 3);  //AC_Chroma

        i_cfg_acc.read_reg_req("STS");
        action
            let rsp <- i_cfg_acc.read_reg_rsp();
            if(tpl_1(rsp)[9:8] != pack(sampling)) begin
                print_fmt($format("ERROR: STS.SMP %0d does not match the build", tpl_1(rsp)[9:8]), RED);
                $fatal(1);
            end
        endaction

        action
            Bit#(16) img_height = fromInteger(valueof(InputHeight));
            Bit#(16) img_width  = fromInteger(valueof(InputWidth));
            i_cfg_acc.write_reg_req("IMSZ", {img_height, img_width});
        endaction
        bjpeg_expect_wr_ok(i_cfg_acc);

        if(sampling == SAMPLING_RUNTIME) seq
            encode_frame(True);
            encode_frame(False);
            encode_frame(True);
        endseq else seq
            encode_frame(sampling != SAMPLING_444);
        endseq

        if(rg_cmp_pass)
            print_fmt($format("=== TestJPEGBitAccuracy PASSED ==="), GREEN);
        else
            action
                print_fmt($format("ERROR: TestJPEGBitAccuracy FAILED"), RED);
                $fatal(1);
            endaction
    endseq;

    FSM i_fsm_test <- mkFSM(main);

    method Action go();
        i_fsm_test.start();
    endmethod

    method Bool done();
        return i_fsm_test.done();
    endmethod

endmodule

endpackage

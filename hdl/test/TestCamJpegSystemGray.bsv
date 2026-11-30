package TestCamJpegSystemGray;

import Clocks :: *;
import Connectable :: *;
import GetPut :: *;
import StmtFSM :: *;
import AXI4_Lite_Master :: *;
import AXI4_Lite_Types :: *;
import AXI4_Stream :: *;
import Axi4Lite :: *;
import BlueCSRCore :: *;
import BlueCSRTb :: *;

import BDPI :: *;
import BayerGray :: *;
import BlueJPEG :: *;
import BlueJPEGRegs :: *;
import BlueJPEGTestHelper :: *;
import CamJpegRegs :: *;
import CamJpegSystem :: *;
import JpegFrameMem :: *;
import TestHelper :: *;
import Types :: *;

typedef 192 GrayTestWidth;
typedef 192 GrayTestHeight;

String gray_input_image = `ASSETS_DIR + "/sample_192x192.bmp";

/*
 * Bayer camera -> gray -> camera system -> frame memory. The camera sends the luma of the test image with every value
 * twice in both directions, so the gray stage has to return the image. The JPEG read from the memory is compared with
 * that of a second gray encoder fed with the image directly, there is no C++ reference for grayscale.
 */
module [Module] mkTestCamJpegSystemGray(TestHandler_ifc);
    Clock                          clk       <- exposeCurrentClock;
    Reset                          rst       <- exposeCurrentReset;
    BlueJPEGCfg_t#(640, 12, 12, 8) cfg       = cam_gray_encoder_cfg(clk, rst);
    BlueJPEG_ifc                   i_encoder <- mkBlueJPEG(cfg);
    BlueJPEG_ifc                   i_ref     <- mkBlueJPEG(cfg);
    JpegFrameMem_ifc               i_mem     <- mkJpegFrameMem;
    BayerGray_ifc                  i_gray    <- mkBayerGray(2048);
    CamJpegSystem_ifc#(8)          i_dut     <- mkCamJpegSystem(i_encoder, i_mem.sink, cam_gray_pixel, 0);
    AXI4_Stream_Wr#(16, 1)         i_cam     <- mkAXI4_Stream_Wr(2);
    AXI4_Stream_Wr#(24, 0)         i_refin   <- mkAXI4_Stream_Wr(2);
    AXI4_Stream_Rd#(8, 0)          i_refout  <- mkAXI4_Stream_Rd(2);

    mkConnection(i_cam.fab,     i_gray.s_raw);
    mkConnection(i_gray.m_gray, i_dut.s_cam);
    mkConnection(i_refin.fab,   i_ref.s_axis);
    mkConnection(i_ref.m_axis,  i_refout.fab);

    let                          defs_jpeg <- build_blue_csr_tb_lookup(blue_jpeg_csrs);
    let                          defs_sys  <- build_blue_csr_tb_lookup(cam_jpeg_regs);
    AXI4_Lite_Master_Rd#(32, 32) i_jpeg_rd <- mkAXI4_Lite_Master_Rd(1);
    AXI4_Lite_Master_Wr#(32, 32) i_jpeg_wr <- mkAXI4_Lite_Master_Wr(4);
    AXI4_Lite_Master_Rd#(32, 32) i_ref_rd  <- mkAXI4_Lite_Master_Rd(1);
    AXI4_Lite_Master_Wr#(32, 32) i_ref_wr  <- mkAXI4_Lite_Master_Wr(4);
    AXI4_Lite_Master_Rd#(32, 32) i_sys_rd  <- mkAXI4_Lite_Master_Rd(1);
    AXI4_Lite_Master_Wr#(32, 32) i_sys_wr  <- mkAXI4_Lite_Master_Wr(4);
    AXI4_Lite_Master_Rd#(32, 32) i_mem_rd  <- mkAXI4_Lite_Master_Rd(1);
    AXI4_Lite_Master_Wr#(32, 32) i_mem_wr  <- mkAXI4_Lite_Master_Wr(4);
    let                          i_jpeg    <- mkBlueCSRTbAccessorAXI4Lite(defs_jpeg, i_jpeg_rd, i_jpeg_wr);
    let                          i_refc    <- mkBlueCSRTbAccessorAXI4Lite(defs_jpeg, i_ref_rd, i_ref_wr);
    let                          i_sys     <- mkBlueCSRTbAccessorAXI4Lite(defs_sys, i_sys_rd, i_sys_wr);

    mkConnection(i_dut.jpeg_csr.rd,   i_jpeg_rd.fab);
    mkConnection(i_dut.jpeg_csr.wr,   i_jpeg_wr.fab);
    mkConnection(i_ref.s_axi_cfg_rd,  i_ref_rd.fab);
    mkConnection(i_ref.s_axi_cfg_wr,  i_ref_wr.fab);
    mkConnection(i_dut.csr.rd,        i_sys_rd.fab);
    mkConnection(i_dut.csr.wr,        i_sys_wr.fab);
    mkConnection(i_mem.csr.rd,        i_mem_rd.fab);
    mkConnection(i_mem.csr.wr,        i_mem_wr.fab);

    Integer   width  = valueOf(GrayTestWidth);
    Integer   height = valueOf(GrayTestHeight);
    UInt#(32) npix   = fromInteger(width * height);
    Bit#(32)  size   = { fromInteger(height), Bit#(16)'(fromInteger(width)) };

    Reg#(UInt#(64)) rg_rgb      <- mkReg(0);
    Reg#(UInt#(64)) rg_luma     <- mkReg(0);
    Reg#(UInt#(64)) rg_ref      <- mkReg(0);
    Reg#(UInt#(32)) rg_ref_len  <- mkReg(0);
    Reg#(Bool)      rg_ref_done <- mkReg(False);
    Reg#(UInt#(32)) rg_i        <- mkReg(0);
    Reg#(UInt#(32)) rg_x        <- mkReg(0);
    Reg#(UInt#(32)) rg_y        <- mkReg(0);
    Reg#(UInt#(32)) rg_n        <- mkReg(0);
    Reg#(UInt#(32)) rg_frames   <- mkReg(0);
    Reg#(Bit#(32))  rg_rsp      <- mkReg(0);
    Reg#(UInt#(32)) rg_size     <- mkReg(0);
    Reg#(UInt#(32)) rg_watchdog <- mkReg(0);
    Reg#(File)      rg_file     <- mkRegU;

    function Action check(Bool condition, Fmt message);
        action
            if(!condition) begin
                $display("ERROR: ", message);
                $finish(1);
            end
        endaction
    endfunction

    rule r_watchdog;
        rg_watchdog <= rg_watchdog + 1;
        check(rg_watchdog < 20000000, $format("gray camera test timeout"));
    endrule

    rule r_reference;
        let beat <- i_refout.pkg.get;
        write_word_SimRAM(rg_ref, extend(rg_ref_len), unpack(zeroExtend(beat.data)));
        rg_ref_len <= rg_ref_len + 1;
        if(beat.last) rg_ref_done <= True;
    endrule

    function Stmt mem_read(Bit#(32) addr);
        return seq
            i_mem_rd.request.put(AXI4_Lite_Read_Rq_Pkg { addr: addr, prot: unpack(0) });
            action
                let r <- i_mem_rd.response.get;
                check(r.resp == OKAY, $format("memory read at %h", addr));
                rg_rsp <= r.data;
            endaction
        endseq;
    endfunction

    function Stmt mem_write(Bit#(32) addr, Bit#(32) data);
        return seq
            i_mem_wr.request.put(AXI4_Lite_Write_Rq_Pkg { addr: addr, data: data, strb: '1, prot: unpack(0) });
            action
                let r <- i_mem_wr.response.get;
                check(r.resp == OKAY, $format("memory write at %h", addr));
            endaction
        endseq;
    endfunction

    function Stmt sys_read(String name);
        return seq
            i_sys.read_reg_req(name);
            action
                let r <- i_sys.read_reg_rsp;
                check(tpl_2(r) == CSR_OKAY, $format("read %s", name));
                rg_rsp <= tpl_1(r);
            endaction
        endseq;
    endfunction

    function ActionValue#(Bit#(8)) luma(UInt#(32) y, UInt#(32) x);
        actionvalue
            let w <- read_word_SimRAM(rg_luma, extend(y * fromInteger(width) + x));
            return truncate(pack(w));
        endactionvalue
    endfunction

    Stmt send_frames = seq
        for(rg_n <= 0; rg_n < rg_frames; rg_n <= rg_n + 1) seq
            for(rg_y <= 0; rg_y < fromInteger(2 * height); rg_y <= rg_y + 1) seq
                for(rg_x <= 0; rg_x < fromInteger(width); rg_x <= rg_x + 1) action
                    let p <- luma(rg_y >> 1, rg_x);
                    i_cam.pkg.put(AXI4_Stream_Pkg { data: { p, p }, user: pack(rg_x == 0 && rg_y == 0), keep: '1, dest: 0, id: 'h2a, last: rg_x + 1 == fromInteger(width) });
                endaction
                delay(16);
            endseq
            delay(4000);
        endseq
    endseq;

    FSM i_source <- mkFSM(send_frames);

    Stmt main = seq
        action
            let rgb  <- create_SimRAM(npix, 4);
            let l    <- create_SimRAM(npix, 4);
            let r    <- create_SimRAM(1000000, 4);
            rg_rgb  <= rgb;
            rg_luma <= l;
            rg_ref  <= r;
        endaction
        action
            let image <- create_ImageLoader(gray_input_image);
            write_to_mem_interleaved_ImageLoader(image, rg_rgb, 0);
        endaction
        for(rg_i <= 0; rg_i < npix; rg_i <= rg_i + 1) action
            let      word <- read_word_SimRAM(rg_rgb, extend(rg_i));
            Bit#(24) rgb  = truncate(pack(word));
            Bit#(32) ycc  = rgb2ycbcr_ref(unpack(rgb[23:16]), unpack(rgb[15:8]), unpack(rgb[7:0]));
            write_word_SimRAM(rg_luma, extend(rg_i), unpack(zeroExtend(ycc[23:16])));
        endaction

        //the reference
        bjpeg_wait_tables_ready(i_refc, rg_rsp);
        i_refc.write_reg_req("IMSZ", size);
        bjpeg_expect_wr_ok(i_refc);
        i_ref.start_frame;
        for(rg_i <= 0; rg_i < npix; rg_i <= rg_i + 1) action
            let w <- read_word_SimRAM(rg_luma, extend(rg_i));
            i_refin.pkg.put(AXI4_Stream_Pkg { data: cam_gray_pixel(truncate(pack(w))), user: 0, keep: '1, dest: 0, id: 0, last: False });
        endaction
        await(rg_ref_done);

        bjpeg_wait_tables_ready(i_jpeg, rg_rsp);
        i_jpeg.write_reg_req("IMSZ", size);
        bjpeg_expect_wr_ok(i_jpeg);
        i_sys.write_reg_req("FRMSZ", size);
        bjpeg_expect_wr_ok(i_sys);
        i_sys.write_reg_req("CTRL", 1);
        bjpeg_expect_wr_ok(i_sys);

        //not armed, the frame passes by
        rg_frames <= 1;
        i_source.start;
        await(i_source.done);
        sys_read("STS");
        while(rg_rsp[2:0] != 0) sys_read("STS");
        delay(1000);
        mem_read('h4);
        check(rg_rsp == 0, $format("STS before arming: %h", rg_rsp));

        //armed during a frame, the following one is captured
        rg_frames <= 3;
        i_source.start;
        delay(30000);
        mem_write(0, 1);
        await(i_source.done);
        sys_read("STS");
        while(rg_rsp[2:0] != 0) sys_read("STS");
        delay(1000);
        mem_read('h0);
        check(rg_rsp == 0, $format("ARM not cleared"));
        mem_read('h4);
        check(rg_rsp == 1, $format("STS %h", rg_rsp));
        mem_read('h8);
        rg_size <= unpack(rg_rsp);
        $display("captured %0d bytes, reference %0d", rg_size, rg_ref_len);
        check(rg_size == rg_ref_len, $format("SIZE %0d, reference %0d", rg_size, rg_ref_len));
        action
            let file <- $fopen("gray_capture.jpg", "wb");
            rg_file <= file;
        endaction
        for(rg_i <= 0; rg_i < rg_size; rg_i <= rg_i + 1) seq
            if(pack(rg_i)[1:0] == 0) mem_read('h40000 + pack(rg_i));
            action
                let      w    <- read_word_SimRAM(rg_ref, extend(rg_i));
                Bit#(8)  want = truncate(pack(w));
                Bit#(8)  got  = case(pack(rg_i)[1:0]) 0: rg_rsp[7:0]; 1: rg_rsp[15:8]; 2: rg_rsp[23:16]; 3: rg_rsp[31:24]; endcase;
                check(got == want, $format("byte %0d: %h, reference %h", rg_i, got, want));
                $fwrite(rg_file, "%c", got);
            endaction
        endseq
        $fclose(rg_file);
        sys_read("FRENC");
        check(rg_rsp == 4, $format("FRENC %0d", rg_rsp));
        sys_read("FRSENT");
        check(rg_rsp == 4, $format("FRSENT %0d", rg_rsp));
        sys_read("FRBAD");
        check(rg_rsp == 0, $format("FRBAD %0d", rg_rsp));
        $display("TestCamJpegSystemGray PASSED (%0d bytes identical)", rg_size);
    endseq;

    FSM i_fsm <- mkFSM(main);

    method go   = i_fsm.start;
    method done = i_fsm.done;
endmodule

endpackage

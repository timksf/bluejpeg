package TestCamJpegSystem;

import Clocks :: *;
import Connectable :: *;
import GetPut :: *;
import StmtFSM :: *;
import AXI4_Lite_Master :: *;
import AXI4_Stream :: *;
import Axi4Lite :: *;
import BlueCSRCore :: *;
import BlueCSRTb :: *;
import EthernetTypes :: *;
import UdpRgmiiCsr :: *;

import BDPI :: *;
import BlueJPEG :: *;
import BlueJPEGRegs :: *;
import BlueJPEGTestHelper :: *;
import CamJpegRegs :: *;
import CamJpegSystem :: *;
import TestHelper :: *;
import Types :: *;
import UdpModel :: *;
import UdpPacketizer :: *;

typedef 192 CamTestWidth;
typedef 192 CamTestHeight;

String cam_input_image = `ASSETS_DIR + "/sample_192x192.bmp";

/*
 * Camera JPEG system with a modeled YUYV camera and UDP sink. The camera sends the test image in 4:2:2 with the pair
 * averages of Cb and Cr, the reference is the C++ encoder in 4:2:2 on the same image. Checks: frames while disabled
 * are not encoded, back-to-back frames are encoded or skipped and every encoded frame matches the reference, a
 * frame with a short line or cut short by the next frame start is completed and counted as bad, SINGLE, and every
 * frame start is counted once.
 */
module [Module] mkTestCamJpegSystem(TestHandler_ifc);
    Clock                          clk          <- exposeCurrentClock;
    Reset                          rst          <- exposeCurrentReset;
    BlueJPEGCfg_t#(640, 12, 12, 8) cfg          = cam_encoder_cfg(clk, rst);
    BlueJPEG_ifc                   i_encoder    <- mkBlueJPEG(cfg);
    UdpPacketizer_ifc              i_packetizer <- mkUdpPacketizer;
    CamJpegSystem_ifc#(16)         i_dut        <- mkCamJpegSystem(i_encoder, i_packetizer.sink, cam_yuyv_pixel, cam_yuyv_black);
    TestHandler_ifc                i_test       <- mkCamJpegSystemTest(i_dut, i_packetizer);
    return i_test;
endmodule

module [Module] mkCamJpegSystemTest#(CamJpegSystem_ifc#(16) i_dut, UdpPacketizer_ifc i_packetizer)(TestHandler_ifc);
    UdpModel_ifc           i_udp <- mkUdpModel;
    AXI4_Stream_Wr#(16, 1) i_cam <- mkAXI4_Stream_Wr(2);

    mkConnection(i_cam.fab,               i_dut.s_cam);
    mkConnection(i_packetizer.tx_header,  i_udp.tx_header);
    mkConnection(i_packetizer.tx_payload, i_udp.tx_payload);

    //the model's receive direction is not used
    let                          defs_jpeg  <- build_blue_csr_tb_lookup(blue_jpeg_csrs);
    let                          defs_sys   <- build_blue_csr_tb_lookup(cam_jpeg_regs);
    AXI4_Lite_Master_Rd#(32, 32) i_jpeg_rd  <- mkAXI4_Lite_Master_Rd(1);
    AXI4_Lite_Master_Wr#(32, 32) i_jpeg_wr  <- mkAXI4_Lite_Master_Wr(4);
    AXI4_Lite_Master_Rd#(32, 32) i_sys_rd   <- mkAXI4_Lite_Master_Rd(1);
    AXI4_Lite_Master_Wr#(32, 32) i_sys_wr   <- mkAXI4_Lite_Master_Wr(4);
    let                          i_jpeg_acc <- mkBlueCSRTbAccessorAXI4Lite(defs_jpeg, i_jpeg_rd, i_jpeg_wr);
    let                          i_sys_acc  <- mkBlueCSRTbAccessorAXI4Lite(defs_sys, i_sys_rd, i_sys_wr);

    mkConnection(i_dut.jpeg_csr.rd, i_jpeg_rd.fab);
    mkConnection(i_dut.jpeg_csr.wr, i_jpeg_wr.fab);
    mkConnection(i_dut.csr.rd,      i_sys_rd.fab);
    mkConnection(i_dut.csr.wr,      i_sys_wr.fab);

    Integer width  = valueOf(CamTestWidth);
    Integer height = valueOf(CamTestHeight);
    UInt#(32) npix = fromInteger(width * height);

    //test data: source RGB as { R, G, B }, its pixels as { Y, Cb, Cr } and the 4:2:2 JPEG reference
    Reg#(UInt#(64)) rg_rgb       <- mkReg(0);
    Reg#(UInt#(64)) rg_ycc       <- mkReg(0);
    Reg#(UInt#(64)) rg_reference <- mkReg(0);
    Reg#(UInt#(32)) rg_ref_len   <- mkReg(0);
    Reg#(UInt#(32)) rg_i         <- mkReg(0);
    Reg#(Bit#(32))  rg_rsp       <- mkReg(0);
    Reg#(UInt#(32)) rg_watchdog  <- mkReg(0);

    //camera source
    Reg#(UInt#(32)) rg_src_x     <- mkReg(0);
    Reg#(UInt#(32)) rg_src_y     <- mkReg(0);
    Reg#(UInt#(32)) rg_src_n     <- mkReg(0);
    Reg#(UInt#(32)) rg_src_count <- mkReg(0);
    Reg#(UInt#(32)) rg_short     <- mkReg('hffffffff);             //line sent two pixels short
    Reg#(UInt#(32)) rg_lines     <- mkReg(fromInteger(height));    //lines of the first frame

    //receiver
    Reg#(UInt#(32)) rg_rx_count  <- mkReg(0);
    Reg#(UInt#(32)) rg_rx_frames <- mkReg(0);
    Reg#(UInt#(32)) rg_rx_ok     <- mkReg(0);
    Reg#(UInt#(32)) rg_rx_other  <- mkReg(0);
    Reg#(Bool)      rg_rx_match  <- mkReg(True);
    Reg#(Bool)      rg_rx_last   <- mkReg(False);
    Reg#(Bool)      rg_rx_done   <- mkReg(False);
    Reg#(UInt#(16)) rg_rx_len    <- mkReg(0);
    Reg#(UInt#(16)) rg_rx_byte   <- mkReg(0);
    Reg#(Bit#(64))  rg_rx_header <- mkReg(0);
    Reg#(File)      rg_file      <- mkRegU;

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
        if(rg_watchdog == 20000000) begin
            $display("ERROR: camera test timeout, %0d frames received", rg_rx_frames);
            $finish(1);
        end
    endrule

    function Stmt read_reg(String name);
        return seq
            i_sys_acc.read_reg_req(name);
            action
                let response <- i_sys_acc.read_reg_rsp;
                check(tpl_2(response) == CSR_OKAY, $format("read %s failed", name));
                rg_rsp <= tpl_1(response);
            endaction
        endseq;
    endfunction

    function Stmt write_reg(String name, Bit#(32) value);
        return seq
            i_sys_acc.write_reg_req(name, value);
            bjpeg_expect_wr_ok(i_sys_acc);
        endseq;
    endfunction

    function UInt#(8) pair_avg(UInt#(8) a, UInt#(8) b) = truncate((zeroExtend(a) + zeroExtend(b) + UInt#(9)'(1)) >> 1);

    //pixel of a line as { C, Y }, the pair average of Cb on even and Cr on odd columns
    function ActionValue#(YC_t) camera_pixel(UInt#(32) y, UInt#(32) x);
        actionvalue
            let     pair  = x & (~1);
            let     w0    <- read_word_SimRAM(rg_ycc, extend(y * fromInteger(width) + pair));
            let     w1    <- read_word_SimRAM(rg_ycc, extend(y * fromInteger(width) + pair + 1));
            YCbCr_t p0    = unpack(truncate(pack(w0)));
            YCbCr_t p1    = unpack(truncate(pack(w1)));
            Bool    odd   = pack(x)[0] == 1;
            return YC_t {
                y: odd ? p1.y : p0.y,
                c: odd ? pair_avg(p0.cr, p1.cr) : pair_avg(p0.cb, p1.cb)
            };
        endactionvalue
    endfunction

    //rg_src_count frames with short blanking, the camera does not wait for the system
    Stmt send_frames = seq
        for(rg_src_n <= 0; rg_src_n < rg_src_count; rg_src_n <= rg_src_n + 1) seq
            for(rg_src_y <= 0; rg_src_y < (rg_src_n == 0 ? rg_lines : fromInteger(height)); rg_src_y <= rg_src_y + 1) seq
                for(rg_src_x <= 0; rg_src_x < fromInteger(width) - (rg_src_y == rg_short ? 2 : 0); rg_src_x <= rg_src_x + 1) action
                    let  p    <- camera_pixel(rg_src_y, rg_src_x);
                    Bool last = rg_src_x + 1 == fromInteger(width) - (rg_src_y == rg_short ? 2 : 0);
                    i_cam.pkg.put(AXI4_Stream_Pkg {
                        data: pack(p),
                        user: pack(rg_src_x == 0 && rg_src_y == 0),
                        keep: '1,
                        dest: 0,
                        id:   'h1e,
                        last: last
                    });
                endaction
                delay(16);
            endseq
            delay(200);
        endseq
    endseq;

    //every frame is compared with the reference, the first is written to cam_capture.jpg
    Stmt receive_frames = seq
        while(True) seq
            rg_rx_count <= 0;
            rg_rx_match <= True;
            rg_rx_done  <= False;
            if(rg_rx_frames == 0) action
                let file <- $fopen("cam_capture.jpg", "wb");
                rg_file <= file;
            endaction
            while(!rg_rx_done) seq
                action
                    let header <- i_udp.receive_header.get;
                    rg_rx_len <= unpack(truncate(header.payload_length)) - 8;
                endaction
                for(rg_rx_byte <= 0; rg_rx_byte < 8; rg_rx_byte <= rg_rx_byte + 1) action
                    let beat <- i_udp.receive_byte.get;
                    rg_rx_header <= (rg_rx_header << 8) | zeroExtend(beat.data);
                endaction
                action
                    check(rg_rx_header[63:56] == 'h4a && rg_rx_header[15:0] == pack(rg_rx_len), $format("packet header"));
                    rg_rx_last <= unpack(rg_rx_header[48]);
                endaction
                for(rg_rx_byte <= 0; rg_rx_byte < rg_rx_len; rg_rx_byte <= rg_rx_byte + 1) action
                    let beat     <- i_udp.receive_byte.get;
                    let expected <- read_word_SimRAM(rg_reference, extend(rg_rx_count));
                    if(rg_rx_count >= rg_ref_len || beat.data != truncate(pack(expected))) rg_rx_match <= False;
                    if(rg_rx_frames == 0) $fwrite(rg_file, "%c", beat.data);
                    rg_rx_count <= rg_rx_count + 1;
                endaction
                if(rg_rx_last) rg_rx_done <= True;
            endseq
            action
                if(rg_rx_frames == 0) $fclose(rg_file);
                Bool ok = rg_rx_match && rg_rx_count == rg_ref_len;
                $display("camera frame %0d: %0d bytes, %s", rg_rx_frames, rg_rx_count, ok ? "identical to C++ reference" : "differs from reference");
                if(ok) rg_rx_ok    <= rg_rx_ok + 1;
                else   rg_rx_other <= rg_rx_other + 1;
                rg_rx_frames <= rg_rx_frames + 1;
            endaction
        endseq
    endseq;

    FSM i_source   <- mkFSM(send_frames);
    FSM i_receiver <- mkFSM(receive_frames);

    Stmt main = seq
        action
            let rgb       <- create_SimRAM(npix, 4);
            let ycc       <- create_SimRAM(npix, 4);
            let reference <- create_SimRAM(1000000, 4);
            rg_rgb       <= rgb;
            rg_ycc       <= ycc;
            rg_reference <= reference;
        endaction
        action
            let image <- create_ImageLoader(cam_input_image);
            write_to_mem_interleaved_ImageLoader(image, rg_rgb, 0);
        endaction

        for(rg_i <= 0; rg_i < npix; rg_i <= rg_i + 1) action
            let      word <- read_word_SimRAM(rg_rgb, extend(rg_i));
            Bit#(24) rgb  = truncate(pack(word));
            write_word_SimRAM(rg_ycc, extend(rg_i), unpack(zeroExtend(rgb2ycbcr_ref(unpack(rgb[23:16]), unpack(rgb[15:8]), unpack(rgb[7:0]))[23:0])));
        endaction
        action
            let length <- jpeg_encode_ref(cam_input_image, 1, rg_reference, 0);
            check(length > 0, $format("empty C++ reference"));
            rg_ref_len <= length;
        endaction

        bjpeg_wait_tables_ready(i_jpeg_acc, rg_rsp);
        i_jpeg_acc.write_reg_req("IMSZ", { fromInteger(height), Bit#(16)'(fromInteger(width)) });
        bjpeg_expect_wr_ok(i_jpeg_acc);
        write_reg("FRMSZ", { fromInteger(height), Bit#(16)'(fromInteger(width)) });
        i_receiver.start;

        //disabled: the frame is counted but not encoded
        rg_src_count <= 1;
        i_source.start;
        await(i_source.done);
        read_reg("FRENC");
        check(rg_rsp == 0, $format("FRENC while disabled: %0d", rg_rsp));

        //back to back: some frames find the encoder busy
        write_reg("CTRL", 1);
        rg_src_count <= 4;
        i_source.start;
        await(i_source.done);

        //a short line, sent when the encoder is idle so the frame is taken
        read_reg("STS");
        while(rg_rsp[2:0] != 0) read_reg("STS");
        rg_short     <= 10;
        rg_src_count <= 1;
        i_source.start;
        await(i_source.done);
        rg_short <= 'hffffffff;
        read_reg("STS");
        while(rg_rsp[2:0] != 0) read_reg("STS");

        //the second frame starts early, it ends the first and is skipped
        rg_lines     <= 100;
        rg_src_count <= 2;
        i_source.start;
        await(i_source.done);
        rg_lines <= fromInteger(height);
        read_reg("STS");
        while(rg_rsp[2:0] != 0) read_reg("STS");

        //SINGLE takes the first of two frames
        write_reg("CTRL", 'h02);
        rg_src_count <= 2;
        i_source.start;
        await(i_source.done);
        read_reg("STS");
        while(rg_rsp[2:0] != 0) read_reg("STS");
        delay(2000);

        read_reg("FRSENT");
        check(unpack(rg_rsp) == rg_rx_frames, $format("FRSENT %0d, received %0d", rg_rsp, rg_rx_frames));
        read_reg("FRENC");
        check(unpack(rg_rsp) == rg_rx_frames, $format("FRENC %0d, received %0d", rg_rsp, rg_rx_frames));
        read_reg("FRBAD");
        check(rg_rsp == 2 && rg_rx_other == 2, $format("FRBAD %0d, other frames %0d", rg_rsp, rg_rx_other));
        read_reg("FRSKIP");
        $display("FRSKIP %0d", rg_rsp);
        check(rg_rsp != 0 && rg_rx_frames + unpack(rg_rsp) == 8, $format("FRSKIP %0d with %0d frames", rg_rsp, rg_rx_frames));
        //one frame while disabled, the second one after SINGLE
        read_reg("FRIN");
        check(rg_rsp == 10, $format("FRIN %0d", rg_rsp));
        read_reg("CTRL");
        check(rg_rsp[1] == 0, $format("SINGLE not cleared"));
        read_reg("PERIOD"); $display("PERIOD %0d", rg_rsp);
        read_reg("INSTL");  $display("INSTL %0d", rg_rsp);
        read_reg("PKTS");   $display("PKTS %0d", rg_rsp);
        $display("TestCamJpegSystem PASSED (%0d frames, %0d identical)", rg_rx_frames, rg_rx_ok);
    endseq;

    FSM i_fsm <- mkFSM(main);

    method go   = i_fsm.start;
    method done = i_fsm.done;
endmodule

endpackage

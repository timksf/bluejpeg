package CamJpegSystem;

import Connectable :: *;
import FIFOF :: *;
import GetPut :: *;
import AXI4_Stream :: *;
import Axi4Lite :: *;
import BlueCSRAXI4LiteAdapter :: *;
import BlueCSRCore :: *;

import BlueJPEG :: *;
import BlueJPEGRegs :: *;
import CamJpegRegs :: *;
import JpegSink :: *;
import Types :: *;

typedef enum { GATE_IDLE, GATE_PASS, GATE_FILL } CamGate_t deriving(Bits, Eq, FShow);

interface CamJpegSystem_ifc#(numeric type w);
    method Bool                             frame_toggle;    //toggles with every frame sent
    interface AXI4_Stream_Rd_Fab#(w, 1)     s_cam;           //one pixel per beat
    interface Axi4LiteSlaveFab_ifc#(32, 32) csr;             //CamJpegRegs
    interface Axi4LiteSlaveFab_ifc#(32, 32) jpeg_csr;        //encoder registers
endinterface

//a YUYV camera in 4:2:2, the receiver's beat is one pixel { C, Y } as the encoder takes it
function Bit#(24) cam_yuyv_pixel(Bit#(16) beat) = zeroExtend(beat);
Bit#(24) cam_yuyv_black = zeroExtend(pack(YC_t { c: 128, y: 16 }));

//a gray camera, one byte per pixel
function Bit#(24) cam_gray_pixel(Bit#(8) beat) = { beat, 16'h0000 };

//encoder settings of a YUYV camera, max_w is the widest frame it takes
function BlueJPEGCfg_t#(max_w, 12, 12, 8) cam_encoder_cfg(Clock clk_dct, Reset rst_dct);
    return BlueJPEGCfg_t {
        slow_clock:          clk_dct,
        slow_reset:          rst_dct,
        _prx_miw:            ?,
        _prx_dsc:            ?,
        _prx_qsc:            ?,
        _prx_pixw:           ?,
        en_tiler:            True,
        double_buffer_tiler: True,
        en_chroma:           True,
        sampling:            SAMPLING_422_IN,
        shallow_dct:         False
    };
endfunction

function BlueJPEGCfg_t#(max_w, 12, 12, 8) cam_gray_encoder_cfg(Clock clk_dct, Reset rst_dct);
    BlueJPEGCfg_t#(max_w, 12, 12, 8) cfg = cam_encoder_cfg(clk_dct, rst_dct);
    cfg.en_chroma = False;
    cfg.sampling  = SAMPLING_444;
    return cfg;
endfunction

/*
 * Camera stream -> frame gate -> encoder -> JPEG sink.
 *
 * Every beat is one pixel, encoder_pixel maps it to the encoder's input. tuser marks the first pixel of a frame and
 * tlast the last pixel of every line.
 *
 * A frame start that finds the gate enabled and the encoder idle starts the encoder, and the gate passes exactly
 * FRMSZ pixels from it. Frames starting while the encoder is busy are skipped. A line of the wrong length or an
 * early frame start ends the pass, and the rest of the frame is filled with fill so the encoder always finishes. The camera
 * stream is always drained, so the receiver never backs up while frames are skipped.
 */
module [Module] mkCamJpegSystem#(BlueJPEG_ifc i_enc, JpegSink_ifc i_sink, function Bit#(24) encoder_pixel(Bit#(w) beat), Bit#(24) fill)(CamJpegSystem_ifc#(w))
    provisos(
        Div#(w, 8, TDiv#(w, 8)),
        Mul#(TDiv#(w, 8), 8, w)
    );
    BlueCSRAccess_ifc#(32, 32, 0, CamJpegRegs_ifc) i_regs <- create_blue_csr(cam_jpeg_regs, False);
    BlueCSR_AXI4Lite_ifc#(32, 32, 0)               i_axi  <- mkBlueCSRAXI4LiteAdapter(i_regs.external, 1, 1);
    CamJpegRegs_ifc                                regs   = i_regs.internal;

    //camera beats, one pixel each
    AXI4_Stream_Rd#(w, 1)          i_cam    <- mkAXI4_Stream_Rd(2);
    FIFOF#(AXI4_Stream_Pkg#(w, 1)) f_pixels <- mkFIFOF;

    mkConnection(i_cam.pkg, toPut(f_pixels));

    //gate -> encoder -> sink
    FIFOF#(AXI4_Stream_Pkg#(24, 0)) f_enc    <- mkFIFOF;
    AXI4_Stream_Wr#(24, 0)          i_pixels <- mkAXI4_Stream_Wr(2);
    AXI4_Stream_Rd#(8, 0)           i_jpeg   <- mkAXI4_Stream_Rd(2);

    mkConnection(toGet(f_enc), i_pixels.pkg);
    mkConnection(i_pixels.fab, i_enc.s_axis);
    mkConnection(i_enc.m_axis, i_jpeg.fab);
    mkConnection(i_jpeg.pkg,   i_sink.jpeg);

    //gate, rg_x and rg_y are zero outside a frame
    Reg#(CamGate_t) rg_state <- mkReg(GATE_IDLE);
    Reg#(UInt#(16)) rg_x     <- mkReg(0);
    Reg#(UInt#(16)) rg_y     <- mkReg(0);
    PulseWire       pw_start <- mkPulseWire;

    Bit#(24) pixel = encoder_pixel(f_pixels.first.data);
    Bool sof       = f_pixels.first.user[0] == 1;
    Bool eol       = f_pixels.first.last;
    Bool wanted    = regs.enable || regs.single;
    Bool take      = sof && wanted && !i_enc.busy;
    Bool line_end  = rg_x + 1 >= regs.width;
    Bool frame_end = line_end && rg_y + 1 >= regs.height;

    function Action pass(Bit#(24) p);
        action
            f_enc.enq(AXI4_Stream_Pkg { data: p, user: 0, keep: '1, dest: 0, id: 0, last: frame_end });
            rg_x <= line_end ? 0 : rg_x + 1;
            rg_y <= frame_end ? 0 : (line_end ? rg_y + 1 : rg_y);
        endaction
    endfunction

    //every frame start is counted as it leaves the input, the ones not encoded as skipped
    function Action drop_pixel();
        action
            f_pixels.deq;
            if(sof) regs.frame_in;
            if(sof && wanted) regs.frame_skip;
        endaction
    endfunction

    //start_frame is ready while the encoder is not busy, so take and start agree
    rule r_start (rg_state == GATE_IDLE && take);
        f_pixels.deq;
        i_enc.start_frame;
        pass(pixel);
        rg_state <= GATE_PASS;
        pw_start.send;
        regs.frame_in;
        regs.frame_enc;
        if(regs.single) regs.clear_single;
    endrule

    rule r_drop (rg_state == GATE_IDLE && !take);
        drop_pixel;
    endrule

    rule r_pass (rg_state == GATE_PASS && !sof);
        f_pixels.deq;
        pass(pixel);
        if(eol != line_end) regs.frame_bad;
        if(frame_end)            rg_state <= GATE_IDLE;
        else if(eol != line_end) rg_state <= GATE_FILL;
    endrule

    //early frame start, drained and counted by r_drain
    rule r_early_start (rg_state == GATE_PASS && sof);
        regs.frame_bad;
        rg_state <= GATE_FILL;
    endrule

    rule r_fill (rg_state == GATE_FILL);
        pass(fill);
        if(frame_end) rg_state <= GATE_IDLE;
    endrule

    rule r_drain (rg_state == GATE_FILL);
        drop_pixel;
    endrule

    //statistics
    Reg#(Bool)     rg_toggle    <- mkReg(False);
    Reg#(Bool)     rg_had_start <- mkReg(False);
    Reg#(Bit#(32)) rg_cycle     <- mkReg(0);
    Reg#(Bit#(32)) rg_last      <- mkReg(0);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_stats;
        if(pw_start) begin
            regs.perf_rst;
            regs.period(rg_had_start ? rg_cycle - rg_last : 0);
            rg_last      <= rg_cycle;
            rg_had_start <= True;
        end
        if(i_sink.packet_sent) regs.packets.tick;
        if(i_sink.frame_done) begin
            regs.frame_sent;
            rg_toggle <= !rg_toggle;
        end
        rg_cycle <= rg_cycle + 1;
    endrule

    //reads the gate's state and FIFOs, so it is scheduled before the gate rules
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_in_stalls (rg_state == GATE_PASS && f_pixels.notEmpty && !f_enc.notFull);
        regs.in_stalls.tick;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_status;
        regs.status(rg_state == GATE_PASS, rg_state == GATE_FILL, i_enc.busy);
    endrule

    method frame_toggle = rg_toggle;

    interface s_cam    = i_cam.fab;
    interface csr      = axi4_lite_slave_fab(i_axi.s_rd, i_axi.s_wr);
    interface jpeg_csr = axi4_lite_slave_fab(i_enc.s_axi_cfg_rd, i_enc.s_axi_cfg_wr);
endmodule

endpackage

package CamJpegSystem;

import Connectable :: *;
import FIFOF :: *;
import GetPut :: *;
import AXI4_Lite_Slave :: *;
import AXI4_Stream :: *;
import BlueCSRAXI4LiteAdapter :: *;
import BlueCSRCore :: *;
import EthernetTypes :: *;
import UdpRgmiiCsr :: *;

import BlueJPEG :: *;
import BlueJPEGRegs :: *;
import CamJpegRegs :: *;
import Types :: *;
import UdpPacketizer :: *;

//frame start on the first pixel, line end on the last pixel of every line
typedef struct {
    Bool sof;
    Bool eol;
} CamSync_t deriving(Bits, Eq, FShow);

typedef enum { GATE_IDLE, GATE_PASS, GATE_FILL } CamGate_t deriving(Bits, Eq, FShow);

//pixel written for the missing part of a bad frame
YCbCr_t cam_fill_pixel = YCbCr_t { y: 16, cb: 128, cr: 128 };

interface CamJpegSystem_ifc;
    interface AXI4_Stream_Rd_Fab#(16, 1)      s_cam;           //YUV444 from the two-lane receiver
    interface AXI4_Lite_Slave_Rd_Fab#(32, 32) s_jpeg_rd;
    interface AXI4_Lite_Slave_Wr_Fab#(32, 32) s_jpeg_wr;
    interface AXI4_Lite_Slave_Rd_Fab#(32, 32) s_sys_rd;
    interface AXI4_Lite_Slave_Wr_Fab#(32, 32) s_sys_wr;
    interface Get#(UdpTxRequest)              tx_header;
    interface EthernetStreamSource_ifc        tx_payload;
    method Bool                               frame_toggle;    //toggles with every frame sent
endinterface

//encoder settings of the camera system, max_w is the widest frame it takes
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
        sampling:            SAMPLING_444,
        shallow_dct:         False
    };
endfunction

/*
 * YUV444 long packet payload, two bytes per beat as the two-lane CSI-2 receiver delivers it, to one pixel per three
 * bytes in the order Y, Cb, Cr. Three beats give two pixels, so at most one pixel leaves per beat. A frame start
 * drops held bytes, a line end drops bytes that do not fill a pixel.
 */
module mkCamYuv444Unpack#(Get#(AXI4_Stream_Pkg#(16, 1)) beats, Put#(Tuple2#(YCbCr_t, CamSync_t)) pixels)(Empty);
    Reg#(UInt#(2)) rg_held <- mkReg(0);
    Reg#(Bit#(8))  rg_b0   <- mkReg(0);
    Reg#(Bit#(8))  rg_b1   <- mkReg(0);
    Reg#(Bool)     rg_sof  <- mkReg(False);

    function Action emit(Bit#(8) y, Bit#(8) cb, Bit#(8) cr, Bool eol);
        return pixels.put(tuple2(YCbCr_t { y: unpack(y), cb: unpack(cb), cr: unpack(cr) }, CamSync_t { sof: rg_sof, eol: eol }));
    endfunction

    rule r_unpack;
        let      beat <- beats.get;
        Bool     sof  = beat.user[0] == 1;
        UInt#(2) held = sof ? 0 : rg_held;
        Bit#(8)  lo   = beat.data[7:0];
        Bit#(8)  hi   = beat.data[15:8];

        case(held)
            0: begin
                rg_b0   <= lo;
                rg_b1   <= hi;
                rg_sof  <= sof;
                rg_held <= beat.last ? 0 : 2;
            end
            1: begin
                emit(rg_b0, lo, hi, beat.last);
                rg_held <= 0;
            end
            default: begin
                emit(rg_b0, rg_b1, lo, beat.last);
                rg_b0   <= hi;
                rg_sof  <= False;
                rg_held <= beat.last ? 0 : 1;
            end
        endcase
    endrule
endmodule

/*
 * Camera stream -> YUV444 unpack -> frame gate -> encoder -> UDP packetizer.
 *
 * A frame start that finds the gate enabled and the encoder idle starts the encoder, and the gate passes exactly
 * FRMSZ pixels from it. Frames starting while the encoder is busy are skipped. A line of the wrong length or an
 * early frame start ends the pass, and the rest of the frame is filled so the encoder always finishes. The camera
 * stream is always drained, so the receiver never backs up while frames are skipped.
 */
module [Module] mkCamJpegSystem#(BlueJPEG_ifc i_enc)(CamJpegSystem_ifc);
    BlueCSRAccess_ifc#(32, 32, 0, CamJpegRegs_ifc) i_regs <- create_blue_csr(cam_jpeg_regs, False);
    BlueCSR_AXI4Lite_ifc#(32, 32, 0)               i_axi  <- mkBlueCSRAXI4LiteAdapter(i_regs.external, 1, 1);
    CamJpegRegs_ifc                                regs   = i_regs.internal;

    //camera beats -> pixels
    AXI4_Stream_Rd#(16, 1)              i_cam    <- mkAXI4_Stream_Rd(2);
    FIFOF#(Tuple2#(YCbCr_t, CamSync_t)) f_pixels <- mkFIFOF;

    mkCamYuv444Unpack(i_cam.pkg, toPut(f_pixels));

    //gate -> encoder -> packetizer
    FIFOF#(AXI4_Stream_Pkg#(24, 0)) f_enc        <- mkFIFOF;
    AXI4_Stream_Wr#(24, 0)          i_pixels     <- mkAXI4_Stream_Wr(2);
    AXI4_Stream_Rd#(8, 0)           i_jpeg       <- mkAXI4_Stream_Rd(2);
    UdpPacketizer_ifc               i_packetizer <- mkUdpPacketizer;

    mkConnection(toGet(f_enc), i_pixels.pkg);
    mkConnection(i_pixels.fab, i_enc.s_axis);
    mkConnection(i_enc.m_axis, i_jpeg.fab);
    mkConnection(i_jpeg.pkg,   i_packetizer.jpeg);

    //gate, rg_x and rg_y are zero outside a frame
    Reg#(CamGate_t) rg_state <- mkReg(GATE_IDLE);
    Reg#(UInt#(16)) rg_x     <- mkReg(0);
    Reg#(UInt#(16)) rg_y     <- mkReg(0);
    PulseWire       pw_start <- mkPulseWire;

    match {.pixel, .sync} = f_pixels.first;
    Bool wanted    = regs.enable || regs.single;
    Bool take      = sync.sof && wanted && !i_enc.busy;
    Bool line_end  = rg_x + 1 >= regs.width;
    Bool frame_end = line_end && rg_y + 1 >= regs.height;

    function Action pass(YCbCr_t p);
        action
            f_enc.enq(AXI4_Stream_Pkg { data: pack(p), user: 0, keep: '1, dest: 0, id: 0, last: frame_end });
            rg_x <= line_end ? 0 : rg_x + 1;
            rg_y <= frame_end ? 0 : (line_end ? rg_y + 1 : rg_y);
        endaction
    endfunction

    //start_frame is ready while the encoder is not busy, so take and start agree
    rule r_start (rg_state == GATE_IDLE && take);
        f_pixels.deq;
        i_enc.start_frame;
        pass(pixel);
        rg_state <= GATE_PASS;
        pw_start.send;
        regs.frame_enc;
        if(regs.single) regs.clear_single;
    endrule

    rule r_drop (rg_state == GATE_IDLE && !take);
        f_pixels.deq;
        if(sync.sof && wanted) regs.frame_skip;
    endrule

    rule r_pass (rg_state == GATE_PASS && !sync.sof);
        f_pixels.deq;
        pass(pixel);
        if(sync.eol != line_end) regs.frame_bad;
        if(frame_end)                 rg_state <= GATE_IDLE;
        else if(sync.eol != line_end) rg_state <= GATE_FILL;
    endrule

    //early frame start, drained by r_drain
    rule r_early_start (rg_state == GATE_PASS && sync.sof);
        regs.frame_bad;
        rg_state <= GATE_FILL;
    endrule

    rule r_fill (rg_state == GATE_FILL);
        pass(cam_fill_pixel);
        if(frame_end) rg_state <= GATE_IDLE;
    endrule

    rule r_drain (rg_state == GATE_FILL);
        f_pixels.deq;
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
        if(i_packetizer.packet_sent) regs.packets.tick;
        if(i_packetizer.frame_done) begin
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

    interface s_cam      = i_cam.fab;
    interface s_jpeg_rd  = i_enc.s_axi_cfg_rd;
    interface s_jpeg_wr  = i_enc.s_axi_cfg_wr;
    interface s_sys_rd   = i_axi.s_rd;
    interface s_sys_wr   = i_axi.s_wr;
    interface tx_header  = i_packetizer.tx_header;
    interface tx_payload = i_packetizer.tx_payload;
    method frame_toggle  = rg_toggle;
endmodule

endpackage

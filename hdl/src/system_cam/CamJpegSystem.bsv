package CamJpegSystem;

import Clocks :: *;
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
import BlueJPEGClockCrossing :: *;
import BlueJPEGRegs :: *;
import CamJpegRegs :: *;
import UdpPacketizer :: *;

typedef struct {
    Bit#(24) pixel;       //{Y, Cb, Cr}
    Bool     sof;         //first pixel of a frame
    Bool     eol;         //last pixel of a line
} CamPixel_t deriving(Bits, Eq, FShow);

typedef enum { GATE_IDLE, GATE_PASS, GATE_FILL } CamGate_t deriving(Bits, Eq, FShow);

//pixel written for the missing part of a bad frame
Bit#(24) cam_fill_pixel = 'h108080;

interface CamJpegSystem_ifc;
    interface AXI4_Stream_Rd_Fab#(16, 1)      s_cam;
    interface AXI4_Lite_Slave_Rd_Fab#(32, 32) s_jpeg_rd;
    interface AXI4_Lite_Slave_Wr_Fab#(32, 32) s_jpeg_wr;
    interface AXI4_Lite_Slave_Rd_Fab#(32, 32) s_sys_rd;
    interface AXI4_Lite_Slave_Wr_Fab#(32, 32) s_sys_wr;
    interface Get#(UdpTxRequest)              tx_header;
    interface EthernetStreamSource_ifc        tx_payload;
    method Bool                               irq;
    method Bool                               busy;
    method Bool                               frame_toggle;    //toggles with every frame sent
endinterface

/*
 * YUV422 camera beats of two bytes, as the two-lane CSI-2 receiver delivers them, to 4:4:4 pixels. A pixel pair
 * shares its chroma, which is repeated for both pixels. The pair's second beat emits the first pixel and holds the
 * second, which leaves with the next pair's first beat, so one beat is taken per cycle. A frame start always begins
 * a pair, a line with an odd beat count loses its last beat. The returned FIFO is unguarded: check notEmpty before
 * first and deq.
 */
module mkCamYuv422To444#(ReadOnly#(CamYuvOrder_t) order, FIFOF#(AXI4_Stream_Pkg#(16, 1)) f_in)(FIFOF#(CamPixel_t));
    FIFOF#(CamPixel_t)       f_out     <- mkUGFIFOF;
    Reg#(Bool)               rg_odd    <- mkReg(False);
    Reg#(Bit#(8))            rg_y0     <- mkReg(0);
    Reg#(Bit#(8))            rg_c0     <- mkReg(0);
    Reg#(Bool)               rg_sof    <- mkReg(False);
    Reg#(Maybe#(CamPixel_t)) rg_second <- mkReg(tagged Invalid);

    Bool y_first = order == ORDER_YUYV || order == ORDER_YVYU;
    Bool u_first = order == ORDER_YUYV || order == ORDER_UYVY;

    (* fire_when_enabled *)
    rule r_convert (f_out.notFull);
        Maybe#(CamPixel_t) out    = rg_second;
        Maybe#(CamPixel_t) second = tagged Invalid;
        if(f_in.notEmpty) begin
            let     beat = f_in.first;
            Bit#(8) y    = y_first ? beat.data[7:0] : beat.data[15:8];
            Bit#(8) c    = y_first ? beat.data[15:8] : beat.data[7:0];
            Bool    sof  = beat.user[0] == 1;
            if(!rg_odd || sof) begin
                f_in.deq;
                rg_y0  <= y;
                rg_c0  <= c;
                rg_sof <= sof;
                rg_odd <= !beat.last;
            end else if(!isValid(rg_second)) begin
                Bit#(8) cb = u_first ? rg_c0 : c;
                Bit#(8) cr = u_first ? c : rg_c0;
                f_in.deq;
                out    = tagged Valid CamPixel_t { pixel: { rg_y0, cb, cr }, sof: rg_sof, eol: False };
                second = tagged Valid CamPixel_t { pixel: { y, cb, cr }, sof: False, eol: beat.last };
                rg_odd <= False;
            end
        end
        if(out matches tagged Valid .p) f_out.enq(p);
        rg_second <= second;
    endrule

    return f_out;
endmodule

module [Module] mkCamEncoder#(Clock clk_dct, Reset rst_dct)(BlueJPEG_ifc);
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
        shallow_dct:         False
    };
    BlueJPEG_ifc i_encoder <- mkBlueJPEG(cfg);
    return i_encoder;
endmodule

//encoder on the current clock, its DCT on clk_dct
module [Module] mkCamJpegSystem#(Clock clk_dct, Reset rst_dct)(CamJpegSystem_ifc);
    BlueJPEG_ifc      i_encoder <- mkCamEncoder(clk_dct, rst_dct);
    CamJpegSystem_ifc i_sys     <- mkCamJpegSystemEncoder(i_encoder);
    return i_sys;
endmodule

//encoder on clk_enc behind a clock crossing, both resets from one source
module [Module] mkCamJpegSystemAsync#(Clock clk_enc, Reset rst_enc, Clock clk_dct, Reset rst_dct)(CamJpegSystem_ifc);
    BlueJPEG_ifc      i_encoder     <- mkCamEncoder(clk_dct, rst_dct, clocked_by clk_enc, reset_by rst_enc);
    BlueJPEG_ifc      i_encoder_cdc <- mkBlueJPEGClockCrossing(clk_enc, rst_enc, i_encoder);
    CamJpegSystem_ifc i_sys         <- mkCamJpegSystemEncoder(i_encoder_cdc);
    return i_sys;
endmodule

/*
 * Camera stream -> YUV422 to 4:4:4 -> frame gate -> encoder -> UDP packetizer.
 *
 * A frame start that finds the gate enabled and the encoder idle starts the encoder, and the gate passes exactly
 * FRMSZ pixels from it. Frames starting while the encoder is busy are skipped. A line of the wrong length or an early frame
 * start ends the pass, and the rest of the frame is filled so the encoder always finishes. The camera stream is
 * always drained, so the receiver never backs up while frames are skipped.
 */
module [Module] mkCamJpegSystemEncoder#(BlueJPEG_ifc i_enc)(CamJpegSystem_ifc);
    BlueCSRAccess_ifc#(32, 32, 0, CamJpegRegs_ifc) i_regs <- create_blue_csr(cam_jpeg_regs, False);
    BlueCSR_AXI4Lite_ifc#(32, 32, 0)               i_axi  <- mkBlueCSRAXI4LiteAdapter(i_regs.external, 1, 1);
    CamJpegRegs_ifc                                regs   = i_regs.internal;

    //camera beats -> pixels
    AXI4_Stream_Rd#(16, 1)          i_cam    <- mkAXI4_Stream_Rd(2);
    FIFOF#(AXI4_Stream_Pkg#(16, 1)) f_beats  <- mkFIFOF;
    FIFOF#(CamPixel_t)              f_pixels <- mkCamYuv422To444(regs.order, f_beats);

    mkConnection(i_cam.pkg, toPut(f_beats));

    //gate -> encoder -> packetizer
    FIFOF#(AXI4_Stream_Pkg#(24, 0)) f_enc        <- mkUGFIFOF;
    AXI4_Stream_Wr#(24, 0)          i_pixels     <- mkAXI4_Stream_Wr(2);
    AXI4_Stream_Rd#(8, 0)           i_jpeg       <- mkAXI4_Stream_Rd(2);
    UdpPacketizer_ifc               i_packetizer <- mkUdpPacketizer;

    mkConnection(i_pixels.fab, i_enc.s_axis);
    mkConnection(i_enc.m_axis, i_jpeg.fab);
    mkConnection(i_jpeg.pkg,   i_packetizer.jpeg);

    rule r_enc_out (f_enc.notEmpty);
        i_pixels.pkg.put(f_enc.first);
        f_enc.deq;
    endrule

    //gate state, owned by r_gate
    Reg#(CamGate_t) rg_state     <- mkReg(GATE_IDLE);
    Reg#(Bool)      rg_enc_seen  <- mkReg(False);
    Reg#(UInt#(16)) rg_x         <- mkReg(0);
    Reg#(UInt#(16)) rg_y         <- mkReg(0);
    Reg#(UInt#(16)) rg_cam_x     <- mkReg(0);
    Reg#(UInt#(16)) rg_cam_lastw <- mkReg(0);
    Reg#(UInt#(16)) rg_cam_lines <- mkReg(0);
    PulseWire       pw_start     <- mkPulseWire;

    //frame progress, owned by r_monitor
    Reg#(Bool)      rg_frame     <- mkReg(False);    //frame start to the last JPEG byte leaving the encoder
    Reg#(Bool)      rg_had_start <- mkReg(False);
    Reg#(Bool)      rg_toggle    <- mkReg(False);
    Reg#(Bit#(32))  rg_cycle     <- mkReg(0);
    Reg#(Bit#(32))  rg_last      <- mkReg(0);

    //rg_x and rg_y are zero outside a frame
    (* fire_when_enabled *)
    rule r_gate;
        UInt#(16)  width     = regs.width;
        UInt#(16)  height    = regs.height;
        Bool       have      = f_pixels.notEmpty;
        Bool       room      = f_enc.notFull;
        CamPixel_t p         = f_pixels.first;
        Bool       wanted    = regs.enable || regs.single;
        Bool       line_end  = rg_x + 1 >= width;
        Bool       frame_end = line_end && rg_y + 1 >= height;
        Bool       take      = False;
        Bool       advance   = False;
        Bool       start     = False;
        Bool       bad       = False;
        Bit#(24)   pixel     = cam_fill_pixel;
        CamGate_t  state     = rg_state;

        case(rg_state)
            GATE_IDLE: begin
                if(have && p.sof && wanted && !i_enc.busy) begin
                    if(room) begin
                        take    = True;
                        advance = True;
                        start   = True;
                        pixel   = p.pixel;
                        state   = GATE_PASS;
                    end
                end else begin
                    take = have;
                end
            end
            GATE_PASS: begin
                if(have && p.sof) begin
                    //early frame start, drained in GATE_FILL
                    bad   = True;
                    state = GATE_FILL;
                end else if(have && room) begin
                    take    = True;
                    advance = True;
                    pixel   = p.pixel;
                    if(p.eol != line_end) begin
                        bad   = True;
                        state = GATE_FILL;
                    end
                end
            end
            GATE_FILL: begin
                take    = have;
                advance = room;
            end
        endcase

        if(start) begin
            i_enc.start_frame;
            pw_start.send;
            regs.frame_enc;
            if(regs.single) regs.clear_single;
        end else if(rg_state != GATE_IDLE && !rg_enc_seen && !i_enc.busy) begin
            //the direct encoder ignores a start during table initialization, so it is repeated until busy
            i_enc.start_frame;
        end

        UInt#(16) nx = rg_x;
        UInt#(16) ny = rg_y;
        if(advance) begin
            f_enc.enq(AXI4_Stream_Pkg { data: pixel, user: 0, keep: '1, dest: 0, id: 0, last: frame_end });
            nx = line_end ? 0 : rg_x + 1;
            ny = frame_end ? 0 : (line_end ? rg_y + 1 : rg_y);
            if(frame_end) state = GATE_IDLE;
        end
        if(bad) regs.frame_bad;

        //camera frame statistics, from every pixel that leaves the converter
        UInt#(16) cam_x     = (take && p.sof) ? 0 : rg_cam_x;
        UInt#(16) cam_lines = (take && p.sof) ? 0 : rg_cam_lines;
        if(take) begin
            f_pixels.deq;
            if(p.sof) begin
                regs.frame_in;
                regs.lines(rg_cam_lines, rg_cam_lastw);
                if(!start && wanted) regs.frame_skip;
            end
            if(p.eol) rg_cam_lastw <= cam_x + 1;
            cam_x     = p.eol ? 0 : cam_x + 1;
            cam_lines = p.eol ? cam_lines + 1 : cam_lines;
        end

        rg_x         <= nx;
        rg_y         <= ny;
        rg_cam_x     <= cam_x;
        rg_cam_lines <= cam_lines;
        rg_enc_seen  <= !start && (rg_enc_seen || i_enc.busy);
        rg_state     <= state;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_monitor;
        Bool in_hs    = i_pixels.fab.tvalid && i_enc.s_axis.tready;
        Bool out_hs   = i_enc.m_axis.tvalid && i_jpeg.fab.tready;
        Bool out_last = out_hs && i_enc.m_axis.tlast;
        Bool frame    = pw_start || rg_frame;

        if(pw_start) begin
            regs.perf_rst;
            regs.period(rg_had_start ? rg_cycle - rg_last : 0);
            rg_last      <= rg_cycle;
            rg_had_start <= True;
        end
        if(frame && !in_hs && i_pixels.fab.tvalid) regs.in_stalls.tick;
        if(out_hs) regs.out_bytes.tick;
        if(frame) regs.enc_cycles.tick;
        if(i_packetizer.packet_sent) regs.packets.tick;
        if(i_packetizer.frame_done) regs.frame_sent;

        rg_cycle    <= rg_cycle + 1;
        rg_frame    <= frame && !out_last;
        if(i_packetizer.frame_done) rg_toggle <= !rg_toggle;
    endrule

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
    method irq           = i_enc.irq;
    method busy          = rg_frame;
    method frame_toggle  = rg_toggle;
endmodule

endpackage

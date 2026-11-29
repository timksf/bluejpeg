package BlueJPEG;

import FIFO :: *;
import FIFOF :: *;
import Assert :: *;
import GetPut :: *;
import Connectable :: *;
import ClientServer :: *;
import SpecialFIFOs :: *;
import DefaultValue :: *;
import ModuleCollect :: *;
import BlueAXI :: *;
import BlueCSRAXI4LiteAdapter :: *;
import BlueCSRCore :: *;
import BlueCSRExport :: *;

import Types :: *;
import PrintUtil :: *;
import DUSource :: *;
import DUProc :: *;
import RLE :: *;
import HuffEncoder :: *;
import JPEGBitstream :: *;
import JPEGFramewriter :: *;
import TableStorage :: *;
import BlueJPEGRegs :: *;

interface BlueJPEG_ifc;
    (*prefix="S_AXIS"*)
    interface AXI4_Stream_Rd_Fab#(24, 0) s_axis;
    (*prefix="M_AXIS"*)
    interface AXI4_Stream_Wr_Fab#(8, 0) m_axis;

    (* prefix="S_AXI_cfg" *)
    interface AXI4_Lite_Slave_Rd_Fab#(32, 32) s_axi_cfg_rd;
    (* prefix="S_AXI_cfg" *)
    interface AXI4_Lite_Slave_Wr_Fab#(32, 32) s_axi_cfg_wr;

    //level interrupt, high while any enabled IRQP bit is pending
    (* always_ready, result="irq" *)
    method Bool irq;

    //a frame is in progress, from start_frame or the accepted CTRL.START until done
    (* always_ready, result="busy" *)
    method Bool busy;

    //request a frame, same effect as writing CTRL.START. Ready while idle, the request is held until the tables
    //are ready, so busy rises in the next cycle
    method Action start_frame();
endinterface

typedef struct {
    Clock                      slow_clock;
    Reset                      slow_reset;
    NumProxy_t#(max_img_width) _prx_miw;
    NumProxy_t#(dct_scale)     _prx_dsc;
    NumProxy_t#(quant_scale)   _prx_qsc;
    NumProxy_t#(pixel_width)   _prx_pixw;
    Bool                       en_tiler;
    Bool                       double_buffer_tiler;
    Bool                       en_chroma;
    Sampling_t                 sampling;       //chroma sampling, other than 4:4:4 needs en_tiler and en_chroma
    Bool                       shallow_dct;
} BlueJPEGCfg_t#(
    numeric type max_img_width,
    numeric type dct_scale,
    numeric type quant_scale,
    numeric type pixel_width
);

typedef enum { S_IDLE, S_CONFIGURE, S_START, S_RUNNING, S_FLUSH, S_DONE } FrameState_t deriving(Bits, Eq, FShow);

//data unit in the MCU: position, last of the MCU, luma, component (0 Y, 1 Cb, 2 Cr)
typedef struct {
    UInt#(3) phase;
    Bool     mcu_end;
    Bool     luma;
    Bit#(2)  comp;
} DUInfo_t deriving(Bits, Eq, FShow);

module [Module] mkBlueJPEG#(BlueJPEGCfg_t#(
        max_imw,
        dct_scale,
        quant_scale,
        pixel_bits
    ) cfg)(BlueJPEG_ifc)
    provisos(
        //quant_scale fits in 32 bits (mkTableStorage, mkDUProc via mkQuantize_RT)
        Add#(a__, quant_scale, 32),

        //JPEG component samples are 8 bits
        Add#(0, pixel_bits, 8),

        //DCT2D widens centered samples by 7 bits
        NumAlias#(dct_bits, TAdd#(pixel_bits, 7)),

        //mkImageTilingEngine: line-width counter fits in BRAM address width (always true)
        Add#(c__, TLog#(max_imw), TLog#(TMul#(max_imw, 8))),

        //mkImageTilingEngine: image-width counter fits in 13-bit configure argument
        Add#(e__, TLog#(max_imw), 13),

        //mkImageTilingEngine: block-column index width fits in BRAM address width
        Add#(f__, TLog#(TDiv#(TLog#(max_imw), 8)), TLog#(TMul#(max_imw, 8))),

        //mkImageTilingEngine: local addresses and counters fit the dual-port buffer
        Add#(TLog#(max_imw), l__, TLog#(TAdd#(TMul#(max_imw, 8), 1))),
        Add#(TLog#(TMul#(max_imw, 8)), m__, TLog#(TMul#(2, TMul#(max_imw, 8)))),
        Add#(TLog#(TMul#(max_imw, 8)), n__, TLog#(TAdd#(TMul#(max_imw, 8), 1))),

        //mkHuffEncoder:
        //dct_bits >= 1
        //dct_bits <= 32
        //flog2
        //truncate in calc_magnitude
        Add#(1, d__, dct_bits),
        Add#(h__, dct_bits, 32),
        Add#(dct_bits, i__, TExp#(TLog#(dct_bits))),
        Add#(4, j__, TLog#(dct_bits))
    );

    staticAssert(valueOf(dct_scale) > 0,        "BlueJPEG DCT scale must be greater than zero");
    staticAssert(valueOf(quant_scale) > 0,      "BlueJPEG quantization scale must be greater than zero");
    staticAssert(valueOf(quant_scale) <= 32,    "BlueJPEG quantization scale must not exceed 32 bits");
    staticAssert(valueOf(pixel_bits) == 8,      "BlueJPEG pixel width must be 8 bits");
    staticAssert(cfg.sampling == SAMPLING_444 || (cfg.en_tiler && cfg.en_chroma), "BlueJPEG 4:2:2 needs the tiler and chroma");

    function print_s = print_mod_pre_color_t_s;

    let fast_clock <- exposeCurrentClock;
    let fast_reset <- exposeCurrentReset;

    let du_proc_cfg = DUProcCfg_t {
        slow_clock       : cfg.slow_clock,
        slow_reset       : cfg.slow_reset,
        buffer_in        : False,
        _dct_scale       : cfg._prx_dsc,
        scale_in_dct     : False,
        transpose_in_dct : False,
        _q_scale         : cfg._prx_qsc,
        debug            : False,
        dct_safe_arith   : False,
        shallow_dct      : cfg.shallow_dct
    };

    //AXI-Lite config

    //requests, address decode and responses registered, so each is a stage of its own
    BlueCSRCfg_t csr_cfg = BlueCSRCfg_t {
        buffer_in:        True,
        buffer_decode:    True,
        buffer_out:       True,
        default_response: CSR_DECERR
    };

    BlueCSRAccess_ifc#(32, 32, 1, BlueJPEGCfg_ifc) i_csrs     <- create_blue_csr_cfg(blue_jpeg_csrs, csr_cfg);
    BlueCSR_AXI4Lite_ifc#(32, 32, 1)               i_axi_csrs <- mkBlueCSRAXI4LiteAdapter(i_csrs.external, 1, 1);

    //optional documentations generation for CSRs
    RegMapDoc_t#(32) doc <- doc_blue_csr(blue_jpeg_csrs);
    // messageM(doc.reg_defs);

    //submodules
    TableStorage_ifc#(quant_scale) i_tables <- mkTableStorage(cfg._prx_qsc, True);

    AXI4_Stream_Rd#(24, 0) i_axis_rd <- mkAXI4_Stream_Rd(1);
    AXI4_Stream_Wr#(8, 0)  i_axis_wr <- mkAXI4_Stream_Wr(1);

    DUSource_ifc    i_source    <- case(cfg.sampling)
                                       SAMPLING_444:     mkDUSource444(cfg._prx_miw, cfg.en_tiler, cfg.double_buffer_tiler, cfg.en_chroma);
                                       SAMPLING_RUNTIME: mkDUSourceRuntime(cfg._prx_miw, cfg.double_buffer_tiler);
                                       default:          mkDUSource422(cfg._prx_miw, cfg.double_buffer_tiler, cfg.sampling == SAMPLING_422);
                                   endcase;
    FIFO#(UInt#(8)) f_du_pixels <- mkFIFO;

    DUProc_ifc#(pixel_bits)    i_du_proc <- mkDUProc_Opt(du_proc_cfg);
    RLE_ifc#(dct_bits)         i_rle     <- mkRLE();
    HuffEncoder_ifc#(dct_bits) i_huff    <- mkHuffEncoder();
    JPEGBitstream_ifc          i_stuffer <- mkJPEGBitstream(False);
    JPEGFramewriter_ifc        i_fwriter <- mkJPEGFramewriter(cfg.en_chroma);

    //table client <-> server connections

    mkConnection(i_du_proc.qtable,    i_tables.quant_scaled);
    mkConnection(i_huff.huff_dc,      i_tables.huff_code_dc_server);
    mkConnection(i_huff.huff_ac,      i_tables.huff_code_ac_server);
    mkConnection(i_fwriter.quant_raw, i_tables.quant_raw);
    mkConnection(i_fwriter.huff_bits, i_tables.huff_bits_server);
    mkConnection(i_fwriter.huff_val,  i_tables.huff_val_server);

    //data path wiring

    mkConnection(i_source.sample, toPut(f_du_pixels));

    //DU processing pipeline (Server chain)
    //pixel dispatch is handled by r_disp_to_duproc below, which also tracks DU boundaries
    mkConnection(i_du_proc.data.response, i_rle.data.request);
    mkConnection(i_rle.data.response,     i_huff.data.request);
    mkConnection(i_huff.data.response,    i_stuffer.data.request);

    //control state

    Reg#(FrameState_t) rg_state       <- mkReg(S_IDLE);
    Reg#(Bool)         rg_booted      <- mkReg(False); //tables were ready once since reset
    PulseWire          pw_pixel_in    <- mkPulseWire;  //a pixel entered the pipeline this cycle
    Reg#(Bool)         rg_start_req   <- mkReg(False); //start_frame accepted, not yet taken by r_start
    PulseWire          pw_start_frame <- mkPulseWire;
    PulseWire          pw_start_taken <- mkPulseWire;

    //DU counting: tracks phase through interleaved MCU scan
    //the last MCU column and row are registered at start, so the position tests are plain compares
    Reg#(Bit#(16)) rg_mcu_x_last <- mkRegU;
    Reg#(Bit#(16)) rg_mcu_y_last <- mkRegU;
    Reg#(Bit#(16)) rg_mcu_x      <- mkReg(0);
    Reg#(Bit#(16)) rg_mcu_y      <- mkReg(0);

    //table writes from AXI-Lite

    rule r_table_write (rg_state == S_IDLE);
        let cmd <- i_csrs.internal.table_write.get();
        i_tables.write_table(cmd.table_type, cmd.addr, cmd.data);
    endrule

    //codegen trigger

    rule r_codegen_trigger (rg_state == S_IDLE && i_csrs.internal.codegen_trig() && !i_tables.codegen_busy());
        i_tables.generate_codes(i_csrs.internal.codegen_type());
        i_csrs.internal.clear_cg_trig();
    endrule

    //status feedback

    rule r_update_status;
        i_csrs.internal.table_sts(i_tables.ready(), i_tables.codegen_busy());
        i_csrs.internal.sampling_sts(cfg.sampling);
    endrule

    //AXIS input -> DU source

    //without the tiler, pixels arrive in block order and pass outside a frame too
    rule r_axis_to_source (rg_state == S_RUNNING || !cfg.en_tiler);
        i_csrs.internal.perf_pixels.tick(); //count ingested pixels
        pw_pixel_in.send;
        let pkg <- i_axis_rd.pkg.get();
        i_source.pixel.put(pkg.data);
    endrule

    //scan data bridge: stuffer -> framewriter

    //the stuffer only holds bytes inside a frame and the framewriter queues them, so the bridge needs no state guard
    //scan_done can rise while the stuffer still holds output bytes, so the bridge drains them before the end marker
    (* descending_urgency = "r_scan_bridge, r_scan_end" *)
    rule r_scan_bridge;
        let b <- i_stuffer.data.response.get();
        i_fwriter.scan_data.put(tagged Valid b);
    endrule

    rule r_scan_end (rg_state == S_FLUSH && i_stuffer.scan_done());
        i_fwriter.scan_data.put(tagged Invalid);
        rg_state <= S_DONE;
    endrule

    //framewriter output -> AXI output

    rule r_byte_out;
        match {.b, .last_byte} <- i_fwriter.byte_out.get();
        AXI4_Stream_Pkg#(8, 0) pkg = AXI4_Stream_Pkg {
            data : b,
            user : 0,
            keep : 1,
            dest : 0,
            last : last_byte,
            id   : ?
        };
        i_axis_wr.pkg.put(pkg);
        i_csrs.internal.perf_byteso.tick();
    endrule

    //sampling of the current frame, a constant unless the build selects it per frame with CTRL.S422
    Reg#(Bool) rg_frame_422 <- mkReg(False);

    function Bool sampling_422(Bool runtime_422);
        return case(cfg.sampling)
            SAMPLING_444:     False;
            SAMPLING_RUNTIME: runtime_422;
            default:          True;
        endcase;
    endfunction

    //DU at an MCU phase, DUs per MCU: grayscale Y, 4:4:4 Y Cb Cr, 4:2:2 Y Y Cb Cr
    function DUInfo_t du_info(UInt#(3) phase, Bool runtime_422);
        Bool     f422     = sampling_422(runtime_422);
        UInt#(3) mcu_dus  = !cfg.en_chroma ? 1 : (f422 ? 4 : 3);
        UInt#(3) luma_dus = f422 ? 2 : 1;
        Bool     luma     = phase < luma_dus;
        return DUInfo_t {
            phase:   phase,
            mcu_end: phase == mcu_dus - 1,
            luma:    luma,
            comp:    luma ? 0 : truncate(pack(phase - (luma_dus - 1)))
        };
    endfunction

    //the current DU with its attributes decoded when the previous DU ends, so the per-sample path reads flip-flops
    Reg#(DUInfo_t) rg_du        <- mkReg(du_info(0, False));
    Reg#(Bit#(6))  rg_du_pix    <- mkReg(0); //pixel index within current DU (0-63)

    //transfer samples from the DU source to DUProc, in the interleaved MCU order of the sampling
    rule r_disp_to_duproc (rg_state == S_RUNNING);
        let p = f_du_pixels.first;
        f_du_pixels.deq;
        i_du_proc.data.request.put(p);

        Bool end_of_mcu = rg_du.mcu_end;
        Bool is_last    = (end_of_mcu && rg_mcu_x == rg_mcu_x_last && rg_mcu_y == rg_mcu_y_last);

        if(rg_du_pix == 0) begin
            PixType_t pt = rg_du.luma ? Luma : Chroma;

            i_du_proc.du_mode.put(pt);
            i_rle.du_comp.put(rg_du.comp);
            i_huff.du_meta.put(HuffDUMeta_t { mode: pt, is_last: is_last });
        end

        if(rg_du_pix == 63) begin
            rg_du_pix <= 0;
            rg_du     <= du_info(end_of_mcu ? 0 : rg_du.phase + 1, rg_frame_422);

            if(end_of_mcu) begin
                if(rg_mcu_x == rg_mcu_x_last) begin
                    rg_mcu_x <= 0;
                    if(rg_mcu_y == rg_mcu_y_last)
                        rg_mcu_y <= 0;
                    else
                        rg_mcu_y <= rg_mcu_y + 1;
                end else begin
                    rg_mcu_x <= rg_mcu_x + 1;
                end
            end

            if(is_last)
                rg_state <= S_FLUSH;
        end else
            rg_du_pix <= rg_du_pix + 1;
    endrule

    //start handling from the CTRL register or the system frame request

    //a pending codegen request runs before a start is accepted
    rule r_start (rg_state == S_IDLE && (i_csrs.internal.start() || rg_start_req) && !i_csrs.internal.codegen_trig() && i_tables.ready());
        //consume each request once, including rejected configurations
        i_csrs.internal.clear_start();
        pw_start_taken.send;
        let cfg_valid = True;

        let width  = i_csrs.internal.img_width();
        let height = i_csrs.internal.img_height();

        //the MCU is 16 pixels wide in 4:2:2 and 8 otherwise, 8 lines high
        Bool     next_422   = sampling_422(i_csrs.internal.s422);
        Bit#(16) mcu_w_mask = next_422 ? 15 : 7;

        if(width == 0 || height == 0 || width > fromInteger(valueOf(max_imw)))
            cfg_valid = False;
        if((width & mcu_w_mask) != 0 || height[2:0] != 0)
            cfg_valid = False;

        Bit#(16) mcu_cols = next_422 ? width >> 4 : width >> 3;
        Bit#(16) mcu_rows = height >> 3;

        rg_state        <= cfg_valid ? S_CONFIGURE : S_IDLE;
        rg_mcu_x_last   <= mcu_cols - 1;
        rg_mcu_y_last   <= mcu_rows - 1;
        rg_mcu_x        <= 0;
        rg_mcu_y        <= 0;
        rg_du           <= du_info(0, i_csrs.internal.s422);
        rg_du_pix       <= 0;
        rg_frame_422    <= next_422;

        if(cfg_valid) begin
            i_csrs.internal.clear_done();
            i_source.configure(truncate(width), next_422);

            i_fwriter.configure(width, height, next_422);
        end else begin
            i_csrs.internal.invalid_cfg();
        end
    endrule

    //start one cycle after configuration so submodules observe their new registers
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_configure (rg_state == S_CONFIGURE);
        //reset DC predictors and scan state before accepting frame pixels
        i_rle.rewind();
        i_huff.rewind();
        i_stuffer.rewind();
        i_csrs.internal.perf_rst();
        rg_state <= S_START;
    endrule

    //keep guarded start handshakes out of the rewind distribution path
    rule r_begin (rg_state == S_START);
        i_source.start();
        i_fwriter.start();
        rg_state <= S_RUNNING;
    endrule

    //frame phases: configure and running, then flush (last DU in the pipeline) and done (framewriter tail)
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_perf;
        if(rg_state == S_RUNNING) i_csrs.internal.perf_cycles.tick();
        if(rg_state == S_RUNNING && !pw_pixel_in) i_csrs.internal.perf_idle.tick();
        if(rg_state == S_FLUSH || rg_state == S_DONE) i_csrs.internal.perf_flush.tick();
        if(rg_state != S_IDLE) i_csrs.internal.perf_frame.tick();
        if(!rg_booted) i_csrs.internal.perf_boot.tick();
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_start_req;
        rg_start_req <= (rg_start_req && !pw_start_taken) || pw_start_frame;
    endrule

    rule r_boot_done (!rg_booted && i_tables.ready());
        rg_booted <= True;
    endrule

    //done handling

    rule r_done (rg_state == S_DONE && i_fwriter.done());
        i_source.stop();
        i_csrs.internal.finish();
        rg_state <= S_IDLE;
    endrule

    //interfaces

    interface s_axis       = i_axis_rd.fab;
    interface m_axis       = i_axis_wr.fab;
    interface s_axi_cfg_rd = i_axi_csrs.s_rd;
    interface s_axi_cfg_wr = i_axi_csrs.s_wr;

    method irq             = i_axi_csrs.irqs[0];
    method busy            = rg_state != S_IDLE || rg_start_req;

    method Action start_frame if(rg_state == S_IDLE && !rg_start_req);
        pw_start_frame.send;
    endmethod

endmodule

endpackage

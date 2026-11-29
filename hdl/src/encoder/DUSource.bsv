package DUSource;

import Connectable :: *;
import FIFO :: *;
import GetPut :: *;

import Types :: *;
import ImageTilingEngine :: *;
import ChannelSplitter :: *;
import ChromaSubsample :: *;
import DUDispatcher :: *;

/*
 * Front end of the encoder: pixels in raster order to component samples in data unit order, 64 samples per DU and
 * the DUs in the interleaved MCU order of the frame's sampling.
 *
 *   4:4:4      MCU 8 x 8, DUs Y, Cb, Cr (grayscale Y only)
 *   4:2:2      MCU 16 x 8, DUs Y, Y, Cb, Cr
 *
 * Every variant tiles through mkImageTilingEngine with 8 x 8 blocks, which in 4:2:2 are the left and right halves
 * of an MCU. Pixels arrive as YCbCr_t, or as YC_t in the low 16 bits for SAMPLING_422_IN. configure sets the width
 * and, for SAMPLING_RUNTIME, the sampling of the next frame. It is called between frames only.
 */
interface DUSource_ifc;
    interface Put#(Bit#(24)) pixel;
    interface Get#(UInt#(8)) sample;

    method Action configure(Bit#(13) width, Bool sub422);
    method Action start();
    method Action stop();
endinterface

//pixels already in block order, no line buffers
module mkTilerBypass(ImageTilingEngine_ifc#(t, mcu_w, mcu_h))
    provisos(
        Bits#(t, t_w)
    );
    FIFO#(t) f_pixels <- mkFIFO;

    interface line_in   = toPut(f_pixels);
    interface block_out = toGet(f_pixels);

    method Action set_img_width(Bit#(13) x) = noAction;
    method Action start()                   = noAction;
    method Action stop()                    = noAction;
endmodule

function DUSource_ifc du_source(Put#(Bit#(24)) pixels, ImageTilingEngine_ifc#(t, 8, 8) tiler, Get#(UInt#(8)) samples);
    return interface DUSource_ifc;
        interface pixel  = pixels;
        interface sample = samples;

        method Action configure(Bit#(13) width, Bool sub422) = tiler.set_img_width(width);
        method start = tiler.start;
        method stop  = tiler.stop;
    endinterface;
endfunction

module mkDUSource444#(NumProxy_t#(max_imw) proxy, Bool en_tiler, Bool double_buffer, Bool en_chroma)(DUSource_ifc)
    provisos(
        //mkImageTilingEngine with 8 x 8 blocks
        Add#(c__, TLog#(max_imw), TLog#(TMul#(max_imw, 8))),
        Add#(e__, TLog#(max_imw), 13),
        Add#(f__, TLog#(TDiv#(TLog#(max_imw), 8)), TLog#(TMul#(max_imw, 8))),
        Add#(TLog#(max_imw), l__, TLog#(TAdd#(TMul#(max_imw, 8), 1))),
        Add#(TLog#(TMul#(max_imw, 8)), m__, TLog#(TMul#(2, TMul#(max_imw, 8)))),
        Add#(TLog#(TMul#(max_imw, 8)), n__, TLog#(TAdd#(TMul#(max_imw, 8), 1)))
    );
    ImageTilingEngine_ifc#(YCbCr_t, 8, 8) i_tiler    <- en_tiler ? mkImageTilingEngine(proxy, double_buffer) : mkTilerBypass;
    ChannelSplitter_ifc                   i_splitter <- mkChannelSplitter;
    DUDispatcher_ifc                      i_disp     <- en_chroma ? mkDUDispatcher : mkDUDispatcherGray;

    mkConnection(i_tiler.block_out, i_splitter.pix);
    mkConnection(i_splitter.y,      i_disp.y);
    mkConnection(i_splitter.cb,     i_disp.cb);
    mkConnection(i_splitter.cr,     i_disp.cr);

    Put#(Bit#(24)) pixels = interface Put;
        method Action put(Bit#(24) p) = i_tiler.line_in.put(unpack(p));
    endinterface;

    return du_source(pixels, i_tiler, i_disp.pix);
endmodule

//average selects YCbCr_t pixels with the chroma pairs averaged, otherwise YC_t pixels pass as they are
module mkDUSource422#(NumProxy_t#(max_imw) proxy, Bool double_buffer, Bool average)(DUSource_ifc)
    provisos(
        //mkImageTilingEngine with 8 x 8 blocks
        Add#(c__, TLog#(max_imw), TLog#(TMul#(max_imw, 8))),
        Add#(e__, TLog#(max_imw), 13),
        Add#(f__, TLog#(TDiv#(TLog#(max_imw), 8)), TLog#(TMul#(max_imw, 8))),
        Add#(TLog#(max_imw), l__, TLog#(TAdd#(TMul#(max_imw, 8), 1))),
        Add#(TLog#(TMul#(max_imw, 8)), m__, TLog#(TMul#(2, TMul#(max_imw, 8)))),
        Add#(TLog#(TMul#(max_imw, 8)), n__, TLog#(TAdd#(TMul#(max_imw, 8), 1)))
    );
    ChromaSubsample_ifc                i_chroma <- average ? mkChromaPairAverage : mkChromaPassThrough;
    ImageTilingEngine_ifc#(YC_t, 8, 8) i_tiler  <- mkImageTilingEngine(proxy, double_buffer);
    DUDispatcher422_ifc                i_disp   <- mkDUDispatcher422;

    mkConnection(i_chroma.pixel_422, i_tiler.line_in);
    mkConnection(i_tiler.block_out,  i_disp.yc);

    return du_source(i_chroma.pixel, i_tiler, i_disp.pix);
endmodule

/*
 * Sampling chosen per frame. One 24-bit line buffer and both dispatchers, 4:2:2 frames pass the pair averager and
 * fill the line buffer with YC_t in the low 16 bits. The sampling only changes between frames, when the pipeline
 * is empty.
 */
module mkDUSourceRuntime#(NumProxy_t#(max_imw) proxy, Bool double_buffer)(DUSource_ifc)
    provisos(
        //mkImageTilingEngine with 8 x 8 blocks
        Add#(c__, TLog#(max_imw), TLog#(TMul#(max_imw, 8))),
        Add#(e__, TLog#(max_imw), 13),
        Add#(f__, TLog#(TDiv#(TLog#(max_imw), 8)), TLog#(TMul#(max_imw, 8))),
        Add#(TLog#(max_imw), l__, TLog#(TAdd#(TMul#(max_imw, 8), 1))),
        Add#(TLog#(TMul#(max_imw, 8)), m__, TLog#(TMul#(2, TMul#(max_imw, 8)))),
        Add#(TLog#(TMul#(max_imw, 8)), n__, TLog#(TAdd#(TMul#(max_imw, 8), 1)))
    );
    Reg#(Bool)                             rg_422     <- mkReg(False);
    FIFO#(Bit#(24))                        f_direct   <- mkFIFO;
    ChromaSubsample_ifc                    i_average  <- mkChromaPairAverage;
    ImageTilingEngine_ifc#(Bit#(24), 8, 8) i_tiler    <- mkImageTilingEngine(proxy, double_buffer);
    ChannelSplitter_ifc                    i_splitter <- mkChannelSplitter;
    DUDispatcher_ifc                       i_disp444  <- mkDUDispatcher;
    DUDispatcher422_ifc                    i_disp422  <- mkDUDispatcher422;

    mkConnection(i_splitter.y,  i_disp444.y);
    mkConnection(i_splitter.cb, i_disp444.cb);
    mkConnection(i_splitter.cr, i_disp444.cr);

    rule r_line_444 (!rg_422);
        i_tiler.line_in.put(f_direct.first);
        f_direct.deq;
    endrule

    rule r_line_422 (rg_422);
        let p <- i_average.pixel_422.get;
        i_tiler.line_in.put(zeroExtend(pack(p)));
    endrule

    rule r_block_444 (!rg_422);
        let p <- i_tiler.block_out.get;
        i_splitter.pix.put(unpack(p));
    endrule

    rule r_block_422 (rg_422);
        let p <- i_tiler.block_out.get;
        i_disp422.yc.put(unpack(truncate(p)));
    endrule

    interface Put pixel;
        method Action put(Bit#(24) p);
            if(rg_422) i_average.pixel.put(p);
            else       f_direct.enq(p);
        endmethod
    endinterface

    interface Get sample;
        method ActionValue#(UInt#(8)) get;
            let s <- rg_422 ? i_disp422.pix.get : i_disp444.pix.get;
            return s;
        endmethod
    endinterface

    method Action configure(Bit#(13) width, Bool sub422);
        i_tiler.set_img_width(width);
        rg_422 <= sub422;
    endmethod

    method start = i_tiler.start;
    method stop  = i_tiler.stop;
endmodule

endpackage

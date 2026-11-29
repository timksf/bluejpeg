package ChromaSubsample;

import FIFO :: *;
import GetPut :: *;
import SpecialFIFOs :: *;

import Types :: *;

//pixels YCbCr_t, or YC_t in the low 16 bits for the pass-through
interface ChromaSubsample_ifc;
    interface Put#(Bit#(24)) pixel;
    interface Get#(YC_t)     pixel_422;
endinterface

//round half up, as the C++ reference
function UInt#(8) pair_average(UInt#(8) a, UInt#(8) b) = truncate((zeroExtend(a) + zeroExtend(b) + UInt#(9)'(1)) >> 1);

/*
 * 4:4:4 to 4:2:2 by averaging the chroma of each horizontal pixel pair, which samples it between the two pixels
 * as JFIF expects. The pair's first pixel is held, the second emits { Y0, Cb } and keeps { Y1, Cr }, which leaves
 * in the next cycle while the following first pixel is held, so one pixel passes per cycle. Pairs start at the
 * first pixel of a frame, so frames hold an even number of pixels.
 */
module mkChromaPairAverage(ChromaSubsample_ifc);
    FIFO#(YCbCr_t)        f_in      <- mkPipelineFIFO;
    FIFO#(YC_t)           f_out     <- mkFIFO;
    Reg#(Maybe#(YCbCr_t)) rg_first  <- mkReg(tagged Invalid);
    Reg#(Maybe#(YC_t))    rg_second <- mkReg(tagged Invalid);

    rule r_first (!isValid(rg_first));
        rg_first <= tagged Valid f_in.first;
        f_in.deq;
    endrule

    rule r_second (rg_first matches tagged Valid .p0 &&& !isValid(rg_second));
        let p1 = f_in.first;
        f_in.deq;
        f_out.enq(YC_t { y: p0.y, c: pair_average(p0.cb, p1.cb) });
        rg_second <= tagged Valid YC_t { y: p1.y, c: pair_average(p0.cr, p1.cr) };
        rg_first  <= tagged Invalid;
    endrule

    rule r_emit_second (rg_second matches tagged Valid .p);
        f_out.enq(p);
        rg_second <= tagged Invalid;
    endrule

    interface Put pixel;
        method Action put(Bit#(24) p) = f_in.enq(unpack(p));
    endinterface

    interface pixel_422 = toGet(f_out);
endmodule

//YC_t pixels that are already 4:2:2
module mkChromaPassThrough(ChromaSubsample_ifc);
    FIFO#(YC_t) f_pixels <- mkFIFO;

    interface Put pixel;
        method Action put(Bit#(24) p) = f_pixels.enq(unpack(truncate(p)));
    endinterface

    interface pixel_422 = toGet(f_pixels);
endmodule

endpackage

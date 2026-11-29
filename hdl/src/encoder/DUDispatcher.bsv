package DUDispatcher;

import FIFO :: *;
import GetPut :: *;
import RegFile :: *;
import SpecialFIFOs :: *;

import Types :: *;

interface DUDispatcher_ifc;
    interface Put#(UInt#(8)) y;
    interface Put#(UInt#(8)) cb;
    interface Put#(UInt#(8)) cr;

    interface Get#(UInt#(8)) pix;
endinterface

//dispatch one 8x8 DU per component in Y, Cb, Cr order

module mkDUDispatcher(DUDispatcher_ifc);

    Reg#(Bit#(2)) rg_phase <- mkReg(0);
    Reg#(Bit#(6)) rg_count <- mkReg(0);

    FIFO#(UInt#(8)) f_out <- mkFIFO;
    FIFO#(UInt#(8)) f_cb  <- mkSizedFIFO(64);
    FIFO#(UInt#(8)) f_cr  <- mkSizedFIFO(64);

    function Bool is_y_phase  = (rg_phase == 0);
    function Bool is_cb_phase = (rg_phase == 1);
    function Bool is_cr_phase = (rg_phase == 2);

    function Action advance_phase();
        action
            rg_phase <= (rg_phase == 2) ? 0 : rg_phase + 1;
        endaction
    endfunction

    function Action fdispatch(UInt#(8) val);
        action
            f_out.enq(val);
            rg_count <= rg_count + 1;
            if(rg_count == 63)
                advance_phase();
        endaction
    endfunction

    //buffer chroma while the splitter supplies the corresponding luma DU
    rule r_dispatch_cb (is_cb_phase);
        fdispatch(f_cb.first);
        f_cb.deq;
    endrule

    rule r_dispatch_cr (is_cr_phase);
        fdispatch(f_cr.first);
        f_cr.deq;
    endrule

    interface y     = toPut(when(is_y_phase,  fdispatch));
    interface cb    = toPut(f_cb);
    interface cr    = toPut(f_cr);

    interface pix   = toGet(f_out);
endmodule

//grayscale: the Y DUs pass, Cb and Cr are dropped
module mkDUDispatcherGray(DUDispatcher_ifc);
    FIFO#(UInt#(8)) f_out <- mkFIFO;

    interface y     = toPut(f_out);
    interface cb    = toPut(constFn(noAction));
    interface cr    = toPut(constFn(noAction));
    interface pix   = toGet(f_out);
endmodule

interface DUDispatcher422_ifc;
    interface Put#(YC_t)     yc;
    interface Get#(UInt#(8)) pix;
endinterface

/*
 * 4:2:2 dispatch. One MCU of 16 x 8 pixels arrives as its left and right 8 x 8 halves in raster order, so the Y
 * samples pass straight through as the two luma DUs. The C samples are written into one 128 entry memory, Cb from
 * the even and Cr from the odd columns in raster order of their 8 x 8 DUs, and leave after the luma DUs as Cb, Cr.
 * One sample leaves per cycle, two per pixel.
 */
module mkDUDispatcher422(DUDispatcher422_ifc);
    Reg#(Bool)                  rg_luma  <- mkReg(True);    //pixels pass, otherwise the chroma memory drains
    Reg#(Bit#(7))               rg_count <- mkReg(0);       //pixel of the MCU, or chroma sample
    RegFile#(Bit#(7), UInt#(8)) i_chroma <- mkRegFileFull;
    FIFO#(UInt#(8))             f_out    <- mkFIFO;

    //pixel { half, row, column } to { Cr, row, half, column / 2 }
    function Bit#(7) chroma_address(Bit#(7) pixel) = { pixel[0], pixel[5:3], pixel[6], pixel[2:1] };

    rule r_chroma (!rg_luma);
        f_out.enq(i_chroma.sub(rg_count));
        rg_count <= rg_count + 1;
        if(rg_count == 127) rg_luma <= True;
    endrule

    interface Put yc;
        method Action put(YC_t p) if(rg_luma);
            f_out.enq(p.y);
            i_chroma.upd(chroma_address(rg_count), p.c);
            rg_count <= rg_count + 1;
            if(rg_count == 127) rg_luma <= False;
        endmethod
    endinterface

    interface pix = toGet(f_out);
endmodule

endpackage

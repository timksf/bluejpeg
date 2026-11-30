package BayerGray;

import BRAM :: *;
import FIFO :: *;
import GetPut :: *;
import AXI4_Stream :: *;

interface BayerGray_ifc;
    interface AXI4_Stream_Rd_Fab#(16, 1) s_raw;      //RAW8, two pixels per beat
    interface AXI4_Stream_Wr_Fab#(8, 1)  m_gray;     //one pixel per beat
endinterface

typedef struct {
    UInt#(9) sum;
    Bool     first;
    Bool     last;
} BayerBeat_t deriving(Bits, Eq, FShow);

/*
 * Bayer RAW8 to gray at half the width and height: one pixel per 2 x 2 cell, the rounded mean of its four values,
 * (R + 2G + B) / 4 for any Bayer order. A beat holds two pixels of a line, the even lines wait in a line buffer of
 * max_beats beats. tuser marks the first beat of a frame and tlast the last of every line on both streams.
 */
module mkBayerGray#(Integer max_beats)(BayerGray_ifc);
    BRAM_Configure cfg = defaultValue;
    cfg.memorySize = max_beats;

    AXI4_Stream_Rd#(16, 1)           i_in    <- mkAXI4_Stream_Rd(2);
    AXI4_Stream_Wr#(8, 1)            i_out   <- mkAXI4_Stream_Wr(2);
    BRAM1Port#(UInt#(12), UInt#(9))  i_line  <- mkBRAM1Server(cfg);
    FIFO#(BayerBeat_t)               f_beat  <- mkFIFO;
    Reg#(Bool)                       rg_odd  <- mkReg(False);     //second line of a cell row
    Reg#(Bool)                       rg_top  <- mkReg(False);     //no line of the frame has left yet
    Reg#(UInt#(12))                  rg_col  <- mkReg(0);

    rule r_beat;
        let      beat  <- i_in.pkg.get;
        Bool     sof   = beat.user[0] == 1;
        Bool     odd   = rg_odd && !sof;
        UInt#(12) col  = sof ? 0 : rg_col;
        UInt#(9) sum   = zeroExtend(unpack(beat.data[7:0])) + zeroExtend(unpack(beat.data[15:8]));

        i_line.portA.request.put(BRAMRequest { write: !odd, responseOnWrite: False, address: col, datain: sum });
        if(odd) f_beat.enq(BayerBeat_t { sum: sum, first: rg_top && col == 0, last: beat.last });

        rg_col <= beat.last ? 0 : col + 1;
        rg_odd <= beat.last ? !odd : odd;
        if(sof)                   rg_top <= True;
        else if(odd && beat.last) rg_top <= False;
    endrule

    rule r_mean;
        let above <- i_line.portA.response.get;
        let beat  = f_beat.first;
        f_beat.deq;
        UInt#(10) sum  = zeroExtend(above) + zeroExtend(beat.sum) + 2;
        Bit#(8)   mean = truncate(pack(sum >> 2));
        i_out.pkg.put(AXI4_Stream_Pkg { data: mean, user: pack(beat.first), keep: '1, dest: 0, id: 0, last: beat.last });
    endrule

    interface s_raw  = i_in.fab;
    interface m_gray = i_out.fab;
endmodule

endpackage

package TestBayerGray;

import FIFO :: *;
import GetPut :: *;
import StmtFSM :: *;
import Vector :: *;
import AXI4_Stream :: *;
import Connectable :: *;

import BDPI :: *;
import BayerGray :: *;
import TestHelper :: *;

//random RAW8 frames with a stalling consumer, values, frame and line marks against the mean of every cell
module [Module] mkTestBayerGray(TestHandler_ifc);
    Integer width  = 20;
    Integer height = 12;

    BayerGray_ifc                          i_dut   <- mkBayerGray(64);
    AXI4_Stream_Wr#(16, 1)                 i_src   <- mkAXI4_Stream_Wr(2);
    AXI4_Stream_Rd#(8, 1)                  i_dst   <- mkAXI4_Stream_Rd(2);
    Vector#(64, Reg#(UInt#(10)))           rg_sums <- replicateM(mkReg(0));
    FIFO#(Tuple3#(Bit#(8), Bool, Bool))    f_exp   <- mkSizedFIFO(64);
    Reg#(UInt#(8))                         rg_x    <- mkReg(0);
    Reg#(UInt#(8))                         rg_y    <- mkReg(0);
    Reg#(UInt#(8))                         rg_n    <- mkReg(0);
    Reg#(UInt#(16))                        rg_seen <- mkReg(0);
    Reg#(UInt#(4))                         rg_wait <- mkReg(0);
    Reg#(Bool)                             rg_ok   <- mkReg(True);

    mkConnection(i_src.fab,    i_dut.s_raw);
    mkConnection(i_dut.m_gray, i_dst.fab);

    rule r_wait;
        rg_wait <= rg_wait + 1;
    endrule

    rule r_check (pack(rg_wait)[0] == 0 || rg_wait > 11);
        let beat <- i_dst.pkg.get;
        match { .data, .first, .last } = f_exp.first;
        f_exp.deq;
        if(beat.data != data || (beat.user[0] == 1) != first || beat.last != last) begin
            $display("ERROR: gray %0d: %h first %b last %b, expected %h %b %b", rg_seen, beat.data, beat.user[0], beat.last, data, first, last);
            rg_ok <= False;
        end
        rg_seen <= rg_seen + 1;
    endrule

    Stmt main = seq
        for(rg_n <= 0; rg_n < 3; rg_n <= rg_n + 1) seq
            for(rg_y <= 0; rg_y < fromInteger(height); rg_y <= rg_y + 1) seq
                for(rg_x <= 0; rg_x < fromInteger(width / 2); rg_x <= rg_x + 1) action
                    let       a   <- rand_pix;
                    let       b   <- rand_pix;
                    UInt#(10) sum = zeroExtend(a) + zeroExtend(b);
                    Bool      eol = rg_x + 1 == fromInteger(width / 2);
                    i_src.pkg.put(AXI4_Stream_Pkg { data: { pack(b), pack(a) }, user: pack(rg_x == 0 && rg_y == 0), keep: '1, dest: 0, id: 'h2a, last: eol });
                    if(pack(rg_y)[0] == 0) rg_sums[rg_x] <= sum;
                    else f_exp.enq(tuple3(truncate(pack((rg_sums[rg_x] + sum + 2) >> 2)), rg_y == 1 && rg_x == 0, eol));
                endaction
            endseq
            //a frame cut after one line and one that ends inside a line, the next frame starts a cell row again
            if(rg_n == 0) seq
                for(rg_x <= 0; rg_x < fromInteger(width / 2); rg_x <= rg_x + 1)
                    i_src.pkg.put(AXI4_Stream_Pkg { data: 'hffff, user: pack(rg_x == 0), keep: '1, dest: 0, id: 'h2a, last: rg_x + 1 == fromInteger(width / 2) });
            endseq
            if(rg_n == 1) i_src.pkg.put(AXI4_Stream_Pkg { data: 'hffff, user: 1, keep: '1, dest: 0, id: 'h2a, last: False });
        endseq
        delay(200);
        if(rg_seen != fromInteger(3 * (width / 2) * (height / 2))) action
            $display("ERROR: %0d gray pixels", rg_seen);
            rg_ok <= False;
        endaction
        if(rg_ok) $display("TestBayerGray PASSED (%0d pixels)", rg_seen);
    endseq;

    FSM i_fsm <- mkFSM(main);

    method go   = i_fsm.start;
    method done = i_fsm.done;
endmodule

endpackage

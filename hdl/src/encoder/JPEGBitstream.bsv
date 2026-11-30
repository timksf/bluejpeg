package JPEGBitstream;

import FIFO :: *;
import FIFOF :: *;
import GetPut :: *;
import ClientServer :: *;
import SpecialFIFOs :: *;

import Types :: *;

typedef enum { SCAN_PACK, SCAN_FLUSH } ScanState_t deriving(Bits, Eq, FShow);

//scan bytes with stuffing, Invalid ends the scan
interface JPEGBitstream_ifc;
    interface Server#(HuffCode_t, Maybe#(Bit#(8))) data;
endinterface

/*
 * Codewords to bytes. The accumulator takes codewords until the last one of a scan, then the remaining bits are padded
 * with ones to a byte and an end marker follows the last byte, so the next scan starts from an empty accumulator.
 */
module mkJPEGBitstream#(Bool buffer_in)(JPEGBitstream_ifc);

    FIFO#(HuffCode_t)      f_in;
    FIFO#(Maybe#(Bit#(8))) f_out   <- mkFIFO;
    FIFO#(Maybe#(Bit#(8))) f_bytes <- mkFIFO;

    if(buffer_in)
        f_in <- mkFIFO;
    else
        f_in <- mkBypassFIFO;

    //only the low rg_bits bits are valid, emission changes the count without clearing data
    //the count CReg allows emission and accumulation in the same cycle
    Reg#(Bit#(64)) rg_buffer  <- mkReg(0);
    Reg#(UInt#(7)) rg_bits[2] <- mkCReg(2, 0);

    //stuffing: after emitting 0xFF, must emit 0x00
    Reg#(Bool) rg_stuff <- mkReg(False);

    Reg#(ScanState_t) rg_state <- mkReg(SCAN_PACK);

    //accept new codeword when buffer has room (port 1 sees emit updates)
    rule r_accumulate (rg_state == SCAN_PACK && rg_bits[1] <= 32);
        let cw = f_in.first;
        f_in.deq;

        Bit#(5)  sz       = cw.huffsize;
        Bit#(32) mask     = ~(32'hffffffff << sz);
        Bit#(64) new_bits = zeroExtend(cw.huffcode & mask);

        rg_buffer  <= (rg_buffer << sz) | new_bits;
        rg_bits[1] <= rg_bits[1] + zeroExtend(unpack(sz));

        if(cw.last) rg_state <= SCAN_FLUSH;
    endrule

    //emit full bytes from the accumulator msb-first (port 0)
    rule r_emit (rg_bits[0] >= 8);
        Bit#(7) shift_amt = pack(rg_bits[0] - 8);
        f_bytes.enq(tagged Valid truncate(rg_buffer >> shift_amt));
        rg_bits[0] <= rg_bits[0] - 8;
    endrule

    //1-bit padding to complete the final byte
    rule r_pad (rg_state == SCAN_FLUSH && rg_bits[0] > 0 && rg_bits[0] < 8);
        Bit#(3) pad  = truncate(pack(8 - rg_bits[0]));
        Bit#(8) ones = ~(8'hff << pad);
        Bit#(8) tail = truncate(rg_buffer);
        rg_buffer  <= zeroExtend((tail << pad) | ones);
        rg_bits[0] <= 8;
    endrule

    //all bits emitted, the end marker follows the last byte
    rule r_end (rg_state == SCAN_FLUSH && rg_bits[0] == 0);
        f_bytes.enq(tagged Invalid);
        rg_state <= SCAN_PACK;
    endrule

    //a registered byte boundary separates extraction from stuffing detection
    rule r_forward (!rg_stuff);
        f_bytes.deq;
        f_out.enq(f_bytes.first);
        rg_stuff <= f_bytes.first == tagged Valid 8'hff;
    endrule

    //emit 0x00 stuffing byte after 0xFF
    rule r_stuff (rg_stuff);
        f_out.enq(tagged Valid 8'h00);
        rg_stuff <= False;
    endrule

    interface data = toGPServer(f_in, f_out);

endmodule

endpackage

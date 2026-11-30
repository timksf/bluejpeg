package JPEGFramewriter;

import FIFO :: *;
import FIFOF :: *;
import Vector :: *;
import GetPut :: *;
import BuildVector :: *;
import ClientServer :: *;
import SpecialFIFOs :: *;

import Types :: *;
import ZigZag :: *;

//complements encoded scan data with all markers and tables required for a
//JPEG/JFIF compliant image:
//SOI -> APP0 -> DQTx(1|2) -> SOF0 -> DHTx(2|4) -> SOS -> scan data -> EOI
//
//scan data arrives via scan_data Put as Maybe#(Bit#(8)):
//tagged Valid byte  -  scan data byte (already byte-stuffed)
//tagged Invalid     -  end-of-scan signal
//
//the FSM issues one item per output byte, a literal byte or a table index
//the index is registered in f_item before the table lookup, so a table read is a stage of its own

typedef enum {
    IDLE,
    STATIC_HEADER,
    DQT_HEAD,
    DQT_DATA,
    DHT_SUM,
    DHT_SUMMED,
    DHT_HEAD,
    DHT_BITS,
    DHT_VAL,
    SOF0,
    SCAN_HEAD,
    SCAN,
    EOI,
    DONE
} State_t deriving(Bits, Eq, FShow);

//source of an output byte, Sum adds a BITS entry to the table's symbol count instead
typedef union tagged {
    Bit#(8)         Literal;
    QuantTableIdx_t Quant;
    HuffBitsIdx_t   Bits;
    HuffBitsIdx_t   Sum;
    HuffValIdx_t    Val;
} FrameSource_t deriving(Bits, Eq, FShow);

typedef struct {
    FrameSource_t source;
    Bool          last;         //last byte of the file
} FrameItem_t deriving(Bits, Eq, FShow);

function HuffTableType_t dht_htt(Bit#(2) tbl);
    return case(tbl)
        0: DC_Luma;
        1: AC_Luma;
        2: DC_Chroma;
        3: AC_Chroma;
    endcase;
endfunction

interface JPEGFramewriter_ifc;
    method Action configure(Bit#(16) width, Bit#(16) height, Bool sub422);
    method Action start();
    method Bool done();

    interface Put#(Maybe#(Bit#(8))) scan_data;
    interface Get#(Tuple2#(Bit#(8), Bool)) byte_out;
endinterface

//the function parameters read the tables
module mkJPEGFramewriter#(
        Bool en_chroma,
        function UInt#(8) quant_raw(QuantTableIdx_t idx),
        function UInt#(8) huff_bits(HuffBitsIdx_t idx),
        function UInt#(8) huff_val(HuffValIdx_t idx)
    )(JPEGFramewriter_ifc);

    FIFO#(Maybe#(Bit#(8)))        f_scan <- mkFIFO;
    FIFOF#(FrameItem_t)           f_item <- mkFIFOF;
    FIFO#(Tuple2#(Bit#(8), Bool)) f_out  <- mkFIFO;

    Reg#(State_t) rg_state <- mkReg(IDLE);

    //configuration
    Reg#(Bit#(16)) rg_width  <- mkRegU;
    Reg#(Bit#(16)) rg_height <- mkRegU;
    Reg#(Bool)     rg_422    <- mkReg(False);

    //byte counter within current state
    Reg#(UInt#(9)) rg_cnt <- mkReg(0);

    //DQT table selector: 0=luma, 1=chroma
    Reg#(Bit#(1)) rg_dqt <- mkReg(0);

    //DHT table selector: 0=DC_Luma, 1=AC_Luma, 2=DC_Chroma, 3=AC_Chroma
    Reg#(Bit#(2)) rg_dht <- mkReg(0);

    //sum(BITS) of the current DHT table
    Reg#(UInt#(9)) rg_huffval_total <- mkRegU;

    function Action issue(FrameSource_t source);
        action
            f_item.enq(FrameItem_t {
                source: source,
                last:   False
            });
        endaction
    endfunction

    function Action issue_byte(Bit#(8) b) = issue(tagged Literal b);

    rule r_lookup;
        let item = f_item.first;
        f_item.deq;

        case(item.source) matches
            tagged Literal .b:   f_out.enq(tuple2(b, item.last));
            tagged Quant   .idx: f_out.enq(tuple2(pack(quant_raw(idx)), item.last));
            tagged Bits    .idx: f_out.enq(tuple2(pack(huff_bits(idx)), item.last));
            tagged Val     .idx: f_out.enq(tuple2(pack(huff_val(idx)), item.last));
            tagged Sum     .idx: rg_huffval_total <= (idx.idx == 0 ? 0 : rg_huffval_total) + extend(huff_bits(idx));
        endcase
    endrule

    //constant header byte lookups

    //SOI + APP0 (JFIF): 20 bytes
    function Bit#(8) jfif_hdr(UInt#(9) idx);
        return case(idx)
            0:  'hFF; 1:  'hD8;                        //SOI
            2:  'hFF; 3:  'hE0;                        //APP0
            4:  'h00; 5:  'h10;                        //Ls=16
            6:  'h4A; 7:  'h46;                        //"JF"
            8:  'h49; 9:  'h46;                        //"IF"
            10: 'h00;                                  //null terminator
            11: 'h01; 12: 'h02;                        //version 1.02
            13: 'h00;                                  //density units: none
            14: 'h00; 15: 'h48;                        //Xdensity = 72
            16: 'h00; 17: 'h48;                        //Ydensity = 72
            18: 'h00; 19: 'h00;                        //no thumbnail
            default: 0;
        endcase;
    endfunction

    //DQT marker header: FF DB 00 43 Pq_Tq  (5 bytes, Lq=67)
    function Bit#(8) dqt_head_byte(UInt#(9) idx, Bit#(1) tq);
        return case(idx)
            0: 'hFF; 1: 'hDB;      //DQT marker
            2: 'h00; 3: 'h43;      //Lq = 2 + 1 + 64 = 67 (16 bits)
            4: zeroExtend(tq);     //Pq=0 (8-bit precision), Tq
            default: 0;
        endcase;
    endfunction

    //SOF0: grayscale uses 1 component, color uses 3 components
    function Bit#(8) sof0_byte(UInt#(9) idx);
        Bit#(8) sampfac = rg_422 ? 'h21 : 'h11;     //4:2:2 samples Y 2 x 1
        if(!en_chroma) begin
            return case(idx)
                0:  'hFF; 1:  'hC0;                     //SOF0 marker
                2:  'h00; 3:  'h0B;                     //Lf = 8 + 3*Nf = 11
                4:  'h08;                               //p = 8 bits
                5:  rg_height[15:8]; 6: rg_height[7:0];
                7:  rg_width[15:8];  8: rg_width[7:0];
                9:  'h01;                               //Nf = 1
                10: 'h01; 11: 'h11;    12: 'h00;        //Y: 1x1, Tqi=0
                default: 0;
            endcase;
        end else begin
            return case(idx)
                0:  'hFF; 1:  'hC0;                     //SOF0 marker
                2:  'h00; 3:  'h11;                     //Lf = 8 + 3*Nf = 17
                4:  'h08;                               //p = 8 bits
                5:  rg_height[15:8]; 6: rg_height[7:0];
                7:  rg_width[15:8];  8: rg_width[7:0];
                9:  'h03;                               //Nf = 3
                10: 'h01; 11: sampfac; 12: 'h00;        //Y:  Hi/Vi per mode, Tqi=0
                13: 'h02; 14: 'h11;    15: 'h01;        //Cb: 1×1, Tqi=1
                16: 'h03; 17: 'h11;    18: 'h01;        //Cr: 1×1, Tqi=1
                default: 0;
            endcase;
        end
    endfunction

    //Tc|Th byte for DHT marker
    function Bit#(8) dht_tc_th(Bit#(2) tbl);
        return case(tbl)
            0: 'h00;   //DC table 0 (luma)
            1: 'h10;   //AC table 0 (luma)
            2: 'h01;   //DC table 1 (chroma)
            3: 'h11;   //AC table 1 (chroma)
        endcase;
    endfunction

    function Bit#(8) dht_head_byte(UInt#(9) idx, Bit#(2) table_id);
        //Lh = 2 + 1 + 16 + sum(BITS)
        Bit#(16) lh = 19 + zeroExtend(pack(rg_huffval_total));
        return case(idx)
            0: 'hFF;        1: 'hC4;        //DHT marker
            2: lh[15:8];    3: lh[7:0];     //Lh
            4: dht_tc_th(table_id);         //Tc|Th
            default: 0;
        endcase;
    endfunction

    //SOS: grayscale uses Ns=1, color uses Ns=3
    function Bit#(8) sos_byte(UInt#(9) idx);
        if(!en_chroma) begin
            return case(idx)
                0: 'hFF; 1: 'hDA;                 //SOS marker
                2: 'h00; 3: 'h08;                 //Ls = 6 + 2*Ns = 8
                4: 'h01;                          //Ns = 1
                5: 'h01; 6: 'h00;                 //Y: Csj=1, Tdj=0, Taj=0
                7: 'h00;                          //Ss = 0
                8: 'h3F;                          //Se = 63
                9: 'h00;                          //Ah = 0, Al = 0
                default: 0;
            endcase;
        end else begin
            return case(idx)
                0:  'hFF; 1:  'hDA;                //SOS marker
                2:  'h00; 3:  'h0C;                //Ls = 6 + 2*Ns = 12
                4:  'h03;                          //Ns = 3
                5:  'h01; 6:  'h00;                //Y:  Csj=1, Tdj=0, Taj=0
                7:  'h02; 8:  'h11;                //Cb: Csj=2, Tdj=1, Taj=1
                9:  'h03; 10: 'h11;                //Cr: Csj=3, Tdj=1, Taj=1
                11: 'h00;                          //Ss = 0
                12: 'h3F;                          //Se = 63
                13: 'h00;                          //Ah = 0, Al = 0
                default: 0;
            endcase;
        end
    endfunction

    function Bool last_dht_table(Bit#(2) tbl);
        return en_chroma ? (tbl == 3) : (tbl == 1);
    endfunction


    //FSM

    //emit SOI + APP0 (20 bytes)
    rule r_static_header (rg_state == STATIC_HEADER);
        issue_byte(jfif_hdr(rg_cnt));
        if(rg_cnt == 19) begin
            rg_cnt   <= 0;
            rg_dqt   <= 0;
            rg_state <= DQT_HEAD;
        end else
            rg_cnt <= rg_cnt + 1;
    endrule

    //emit DQT marker header (5 bytes)
    rule r_dqt_head (rg_state == DQT_HEAD);
        issue_byte(dqt_head_byte(rg_cnt, rg_dqt));
        if(rg_cnt == 4) begin
            rg_cnt   <= 0;
            rg_state <= DQT_DATA;
        end else
            rg_cnt <= rg_cnt + 1;
    endrule

    //JPEG spec (ITU-T T.81, B.2.4.1) requires DQT values in zigzag scan order
    let dqt_zigzag = zigzag_indices(False);

    //64 quantization table values
    rule r_dqt_data (rg_state == DQT_DATA);
        Bit#(6) scan_idx = truncate(pack(rg_cnt));
        issue(tagged Quant QuantTableIdx_t {
            pt:  (rg_dqt == 0) ? Luma : Chroma,
            idx: fromInteger(dqt_zigzag[scan_idx])
        });
        if(rg_cnt == 63) begin
            rg_cnt <= 0;
            if(en_chroma && rg_dqt == 0) begin
                rg_dqt   <= 1;
                rg_state <= DQT_HEAD;
            end else
                rg_state <= DHT_SUM;
        end else
            rg_cnt <= rg_cnt + 1;
    endrule

    HuffBitsIdx_t bits_idx = HuffBitsIdx_t {
        htt: dht_htt(rg_dht),
        idx: truncate(pack(rg_cnt))
    };

    //sum(BITS[0..15]) goes into the DHT header
    rule r_dht_sum (rg_state == DHT_SUM);
        issue(tagged Sum bits_idx);
        if(rg_cnt == 15) begin
            rg_cnt   <= 0;
            rg_state <= DHT_SUMMED;
        end else
            rg_cnt <= rg_cnt + 1;
    endrule

    rule r_dht_summed (rg_state == DHT_SUMMED && !f_item.notEmpty);
        rg_state <= DHT_HEAD;
    endrule

    //emit DHT marker: FF C4 Lh_hi Lh_lo Tc_Th  (5 bytes)
    rule r_dht_head (rg_state == DHT_HEAD);
        issue_byte(dht_head_byte(rg_cnt, rg_dht));
        if(rg_cnt == 4) begin
            rg_cnt   <= 0;
            rg_state <= DHT_BITS;
        end else
            rg_cnt <= rg_cnt + 1;
    endrule

    function Action end_dht();
        action
            rg_cnt <= 0;
            if(last_dht_table(rg_dht))
                rg_state <= SOF0;
            else begin
                rg_dht   <= rg_dht + 1;
                rg_state <= DHT_SUM;
            end
        endaction
    endfunction

    //emit 16 BITS bytes
    rule r_dht_bits (rg_state == DHT_BITS);
        issue(tagged Bits bits_idx);
        if(rg_cnt == 15) begin
            if(rg_huffval_total == 0) end_dht;
            else begin
                rg_cnt   <= 0;
                rg_state <= DHT_VAL;
            end
        end else
            rg_cnt <= rg_cnt + 1;
    endrule

    //emit HUFFVAL bytes
    rule r_dht_val (rg_state == DHT_VAL);
        issue(tagged Val HuffValIdx_t {
            htt: dht_htt(rg_dht),
            idx: truncate(pack(rg_cnt))
        });
        if(rg_cnt + 1 == rg_huffval_total) end_dht;
        else                               rg_cnt <= rg_cnt + 1;
    endrule

    //emit SOF0 frame header (19 bytes)
    rule r_sof0 (rg_state == SOF0);
        issue_byte(sof0_byte(rg_cnt));
        if(rg_cnt == (en_chroma ? 18 : 12)) begin
            rg_cnt   <= 0;
            rg_dht   <= 0;
            rg_state <= SCAN_HEAD;
        end else
            rg_cnt <= rg_cnt + 1;
    endrule

    //emit SOS header (14 bytes)
    rule r_scan_header (rg_state == SCAN_HEAD);
        issue_byte(sos_byte(rg_cnt));
        if(rg_cnt == (en_chroma ? 13 : 9)) begin
            rg_cnt   <= 0;
            rg_state <= SCAN;
        end else
            rg_cnt <= rg_cnt + 1;
    endrule

    //passthrough scan data, tagged Invalid signals the end of the scan
    rule r_scan (rg_state == SCAN);
        let mb = f_scan.first; f_scan.deq;
        case(mb) matches
            tagged Valid .b: issue_byte(b);
            tagged Invalid: begin
                rg_state <= EOI;
                rg_cnt   <= 0;
            end
        endcase
    endrule

    //emit EOI marker (FF D9)
    rule r_eoi (rg_state == EOI);
        f_item.enq(FrameItem_t {
            source: tagged Literal (rg_cnt == 0 ? 'hFF : 'hD9),
            last:   rg_cnt == 1
        });
        if(rg_cnt == 1) begin
            rg_state <= DONE;
            rg_cnt   <= 0;
        end else
            rg_cnt <= rg_cnt + 1;
    endrule


    method Action configure(Bit#(16) width, Bit#(16) height, Bool sub422);
        rg_422    <= sub422;
        rg_width  <= width;
        rg_height <= height;
    endmethod

    method Action start() if(rg_state == IDLE || rg_state == DONE);
        rg_state <= STATIC_HEADER;
        rg_cnt   <= 0;
    endmethod

    method Bool done() = rg_state == DONE && !f_item.notEmpty;

    interface scan_data = toPut(f_scan);
    interface byte_out  = toGet(f_out);

endmodule

endpackage

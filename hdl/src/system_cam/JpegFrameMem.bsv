package JpegFrameMem;

import BRAM :: *;
import GetPut :: *;
import Vector :: *;
import AXI4_Stream :: *;
import Axi4Lite :: *;
import BlueCSRAXI4LiteAdapter :: *;
import BlueCSRCore :: *;

import JpegSink :: *;

interface JpegFrameMem_ifc;
    interface JpegSink_ifc                  sink;
    interface Axi4LiteSlaveFab_ifc#(32, 32) csr;
endinterface

typedef 16 FrameMemAddr;        //65536 words, 256 KB

/*
 * Register map and memory of one captured JPEG. ARM captures the next frame that starts, every other frame passes by
 * and never stalls the encoder. The bytes are at 0x40000, the first one in bits 7:0 of the first word.
 */
module [BlueCSRCtx_t#(32, 32)] jpeg_frame_mem_regs(JpegSink_ifc);
    BRAM_Configure cfg_mem = defaultValue;
    Integer        bytes   = 4 * valueOf(TExp#(FrameMemAddr));

    BRAM2Port#(UInt#(FrameMemAddr), Bit#(32)) i_mem      <- mkBRAM2Server(cfg_mem);
    Reg#(Bool)                                rg_start   <- mkReg(True);      //the next byte starts a frame
    Reg#(Bool)                                rg_capture <- mkReg(False);
    Reg#(UInt#(32))                           rg_count   <- mkReg(0);
    Reg#(Vector#(4, Bit#(8)))                 rg_word    <- mkRegU;
    PulseWire                                 pw_begin   <- mkPulseWire;
    PulseWire                                 pw_end     <- mkPulseWire;
    PulseWire                                 pw_frame   <- mkPulseWire;
    Wire#(UInt#(32))                          w_size     <- mkDWire(0);

    csr_regmap_def("JpegFrameMem", "One captured JPEG");

    csr_reg_def('h00, "CTRL", "Capture control");
    let rg_arm  <- csr_reg_hu('h00, False, 0, pw_end ? tagged Valid False : tagged Invalid, "ARM", "Arm", "Captures the next frame that starts, cleared when it is complete.");

    csr_reg_def('h04, "STS", "Capture status");
    let rg_done <- csr_reg_ho('h04, False, 0, pw_begin ? tagged Valid False : pw_end ? tagged Valid True : tagged Invalid, "DONE", "Done", "A complete frame is in the memory.");
    let rg_busy <- csr_reg_ro('h04, False, 1, "BUSY", "Busy", "A frame is being captured.");

    csr_reg_def('h08, "SIZE", "JPEG bytes of the captured frame");
    let rg_size <- csr_reg_ho('h08, UInt#(32)'(0), 0, pw_end ? tagged Valid w_size : tagged Invalid, "BYTES", "Bytes", "More than 262144 means the frame did not fit, its end is missing.");

    csr_region_bram('h40000, bytes, True, CSR_SLVERR, i_mem.portB, "JPEG", "JPEG bytes, the first one in bits 7:0 of the first word");

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_status;
        rg_busy <= rg_capture;
    endrule

    method frame_done  = pw_frame;
    method packet_sent = False;

    interface Put jpeg;
        method Action put(AXI4_Stream_Pkg#(8, 0) b);
            Bool              begins = rg_start && rg_arm;
            UInt#(32)         count  = begins ? 0 : rg_count;
            Bit#(2)           lane   = truncate(pack(count));
            Vector#(4, Bit#(8)) word = rg_word;
            word[lane] = b.data;

            if(begins || rg_capture) begin
                if((lane == 3 || b.last) && count < fromInteger(bytes))
                    i_mem.portA.request.put(BRAMRequest { write: True, responseOnWrite: False, address: truncate(count >> 2), datain: pack(word) });
                rg_word    <= word;
                rg_count   <= count + 1;
                rg_capture <= !b.last;
                if(begins) pw_begin.send;
                if(b.last) begin
                    pw_end.send;
                    w_size <= count + 1;
                end
            end
            rg_start <= b.last;
            if(b.last) pw_frame.send;
        endmethod
    endinterface
endmodule

module [Module] mkJpegFrameMem(JpegFrameMem_ifc);
    BlueCSRAccess_ifc#(32, 32, 0, JpegSink_ifc) i_regs <- create_blue_csr(jpeg_frame_mem_regs, True);
    BlueCSR_AXI4Lite_ifc#(32, 32, 0)            i_axi  <- mkBlueCSRAXI4LiteAdapter(i_regs.external, 1, 1);

    interface sink = i_regs.internal;
    interface csr  = axi4_lite_slave_fab(i_axi.s_rd, i_axi.s_wr);
endmodule

endpackage

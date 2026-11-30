package UdpPacketizer;

import BRAMFIFO :: *;
import FIFOF :: *;
import GetPut :: *;
import AXI4_Stream :: *;
import EthernetTypes :: *;
import UdpRgmiiCsr :: *;

typedef enum { PACKET_REQUEST, PACKET_HEADER, PACKET_PAYLOAD, PACKET_FINAL } UdpPacketState_t deriving(Bits, Eq, FShow);

typedef struct {
    UInt#(11) length;
    Bool      last;
} UdpPacket_t deriving(Bits, Eq, FShow);

interface UdpPacketizer_ifc;
    method Bool                            frame_done;
    method Bool                            packet_sent;
    interface Put#(AXI4_Stream_Pkg#(8, 0)) jpeg;
    interface Get#(UdpTxRequest)           tx_header;
    interface EthernetStreamSource_ifc     tx_payload;
endinterface

module mkUdpPacketizer(UdpPacketizer_ifc);
    //two packets of byte storage allow collection to overlap transmission
    FIFOF#(Bit#(8))        f_bytes           <- mkSizedBRAMFIFOF(2048);
    FIFOF#(UdpPacket_t)    f_packets         <- mkSizedFIFOF(2);
    AXI4_Stream_Wr#(8, 1)  i_out             <- mkAXI4_Stream_Wr(2);
    Reg#(UInt#(11))        rg_collect_length <- mkReg(0);
    Reg#(UdpPacketState_t) rg_state          <- mkReg(PACKET_REQUEST);
    Reg#(UdpPacket_t)      rg_packet         <- mkRegU;
    Reg#(UInt#(3))         rg_header_index   <- mkReg(0);
    Reg#(UInt#(11))        rg_sent           <- mkReg(0);
    Reg#(Bit#(16))         rg_frame          <- mkReg(0);
    Reg#(Bit#(16))         rg_sequence       <- mkReg(0);
    PulseWire              pw_packet         <- mkPulseWire;
    PulseWire              pw_frame          <- mkPulseWire;
    Wire#(Bool)            w_ready           <- mkDWire(False);

    rule r_header (rg_state == PACKET_HEADER);
        Bit#(16) length = zeroExtend(pack(rg_packet.length));
        Bit#(8)  data   = case(rg_header_index)
            0: 'h4a;
            1: zeroExtend(pack(rg_packet.last));
            2: rg_frame[15:8];
            3: rg_frame[7:0];
            4: rg_sequence[15:8];
            5: rg_sequence[7:0];
            6: length[15:8];
            7: length[7:0];
        endcase;
        i_out.pkg.put(AXI4_Stream_Pkg { data: data, keep: 1, user: 0, dest: 0, id: 0, last: False });
        rg_header_index <= rg_header_index + 1;
        if(rg_header_index == 7) rg_state <= PACKET_PAYLOAD;
    endrule

    rule r_payload (rg_state == PACKET_PAYLOAD);
        Bool last = rg_sent + 1 == rg_packet.length;
        i_out.pkg.put(AXI4_Stream_Pkg { data: f_bytes.first, keep: 1, user: 0, dest: 0, id: 0, last: last });
        f_bytes.deq;
        rg_sent <= last ? 0 : rg_sent + 1;
        if(last) rg_state <= PACKET_FINAL;
    endrule

    //finish at the UDP boundary handshake, rather than at the local output queue
    rule r_final (rg_state == PACKET_FINAL && w_ready && i_out.fab.tvalid && i_out.fab.tlast);
        rg_state    <= PACKET_REQUEST;
        rg_sequence <= rg_packet.last ? 0 : rg_sequence + 1;
        pw_packet.send;
        if(rg_packet.last) begin
            rg_frame <= rg_frame + 1;
            pw_frame.send;
        end
    endrule

    method frame_done  = pw_frame;
    method packet_sent = pw_packet;

    interface Put jpeg;
        method Action put(AXI4_Stream_Pkg#(8, 0) byte_in);
            f_bytes.enq(byte_in.data);
            Bool complete = byte_in.last || rg_collect_length == 1023;
            rg_collect_length <= complete ? 0 : rg_collect_length + 1;
            if(complete) f_packets.enq(UdpPacket_t { length: rg_collect_length + 1, last: byte_in.last });
        endmethod
    endinterface

    interface Get tx_header;
        method ActionValue#(UdpTxRequest) get if(rg_state == PACKET_REQUEST);
            let packet = f_packets.first;
            f_packets.deq;
            rg_packet <= packet;
            rg_state  <= PACKET_HEADER;
            return UdpTxRequest { payload_length: zeroExtend(pack(packet.length)) + 8, checksum: 0 };
        endmethod
    endinterface

    interface EthernetStreamSource_ifc tx_payload;
        method Action ptready(Bool ready);
            w_ready <= ready;
            i_out.fab.ptready(ready);
        endmethod
        method tvalid = i_out.fab.tvalid;
        method tdata  = i_out.fab.tdata;
        method tlast  = i_out.fab.tlast;
        method tuser  = i_out.fab.tuser;
        method tkeep  = i_out.fab.tkeep;
        method tDest  = i_out.fab.tDest;
        method tid    = i_out.fab.tid;
    endinterface
endmodule

endpackage

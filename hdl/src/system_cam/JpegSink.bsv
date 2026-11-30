package JpegSink;

import GetPut :: *;
import AXI4_Stream :: *;

//where the JPEG bytes of the camera system go
interface JpegSink_ifc;
    method Bool                            frame_done;      //pulse, the last byte of a frame has left
    method Bool                            packet_sent;     //pulse per packet, if the sink has packets
    interface Put#(AXI4_Stream_Pkg#(8, 0)) jpeg;
endinterface

endpackage

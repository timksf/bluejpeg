package UdpBoardPins;

import Clocks :: *;

import PA200T_Pads :: *;

(* always_ready, always_enabled *)
interface UdpPadIn_ifc;
    method Action  pad(Bit#(1) value);
    method Bit#(1) value;
endinterface

//the pad has no reset, its value is sampled by logic in the supplied clock domain
(* no_default_clock, no_default_reset *)
module mkUdpPadIn#(Clock pad_clk)(UdpPadIn_ifc);
    PadIn_ifc#(1) i_pad <- pad_in_async(pad_clk);

    method pad   = i_pad.pad;
    method value = i_pad.i;
endmodule

endpackage

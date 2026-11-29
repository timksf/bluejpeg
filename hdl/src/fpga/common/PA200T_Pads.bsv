package PA200T_Pads;

import Clocks :: *;
import Vector :: *;

import BlueXilinx :: *;

/*
 * Pad helpers on the bluetech IBUF and OBUF primitives, for tops whose logic runs on an internal
 * clock that the synthesized top cannot export.
 *   pad_out       an OBUF per bit, the pins leave without a clock
 *   pad_in        IBUFs in a top-level pad clock, presented unsynchronized in the current clock
 *   pad_in_async  IBUFs in a top-level pad clock, presented without a clock (for module arguments)
 * Bidirectional pins use iobuf directly.
 */
module pad_out#(Bit#(n) value)(ReadOnly#(Bit#(n)));
    Clock                          clk    <- exposeCurrentClock;
    Vector#(n, ReadOnly#(Bit#(1))) i_pins = newVector;
    for(Integer idx = 0; idx < valueOf(n); idx = idx + 1) begin
        ReadOnly#(Bit#(1)) i_buf <- obuf(value[idx]);
        i_pins[idx] <- mkPinValue(clk, i_buf);
    end

    function Bit#(1) get_pin(ReadOnly#(Bit#(1)) p) = p;

    method _read = pack(map(get_pin, i_pins));
endmodule

(* always_ready *)
interface PadIn_ifc#(numeric type n);
    (* always_enabled *)
    method Action  pad(Bit#(n) v);      //top-level port, in the pad clock
    method Bit#(n) i;                   //asynchronous
endinterface

module ibufs#(Bit#(n) pad)(ReadOnly#(Bit#(n)));
    Vector#(n, ReadOnly#(Bit#(1))) i_bufs = newVector;
    for(Integer idx = 0; idx < valueOf(n); idx = idx + 1)
        i_bufs[idx] <- ibuf(pad[idx]);

    function Bit#(1) get_bit(ReadOnly#(Bit#(1)) b) = b;

    method _read = pack(map(get_bit, i_bufs));
endmodule

module pad_in#(Clock clk_pad)(PadIn_ifc#(n));
    Clock              clk     <- exposeCurrentClock;
    Wire#(Bit#(n))     w_pad   <- mkDWire(0, clocked_by clk_pad, reset_by noReset);
    ReadOnly#(Bit#(n)) i_buf   <- ibufs(w_pad, clocked_by clk_pad, reset_by noReset);
    ReadOnly#(Bit#(n)) i_cross <- mkNullCrossingWire(clk, i_buf, clocked_by clk_pad, reset_by noReset);

    method Action pad(v);
        w_pad <= v;
    endmethod

    method i = i_cross;
endmodule

(* no_default_clock, no_default_reset *)
module pad_in_async#(Clock clk_pad)(PadIn_ifc#(n));
    Wire#(Bit#(n))     w_pad   <- mkDWire(0, clocked_by clk_pad, reset_by noReset);
    ReadOnly#(Bit#(n)) i_buf   <- ibufs(w_pad, clocked_by clk_pad, reset_by noReset);
    ReadOnly#(Bit#(n)) i_cross <- mkNullCrossingWire(noClock, i_buf, clocked_by clk_pad, reset_by noReset);

    method Action pad(v);
        w_pad <= v;
    endmethod

    method i = i_cross;
endmodule

endpackage

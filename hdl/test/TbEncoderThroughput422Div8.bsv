package TbEncoderThroughput422Div8;

import TbEncoderThroughput :: *;
import TestHelper :: *;
import Types :: *;

module [Module] mkTbEncoderThroughput422Div8(TestHandler_ifc);
    let i_test <- mkEncoderThroughput(8, False, SAMPLING_422);
    return i_test;
endmodule

endpackage

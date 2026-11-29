package TbEncoderThroughputShallow;

import TbEncoderThroughput :: *;
import TestHelper :: *;
import Types :: *;

//DCT at one eighth of the main clock with two register stages per pass
module [Module] mkTbEncoderThroughputShallow(TestHandler_ifc);
    let i_test <- mkEncoderThroughput(8, True, SAMPLING_444);
    return i_test;
endmodule

endpackage

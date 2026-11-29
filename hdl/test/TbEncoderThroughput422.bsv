package TbEncoderThroughput422;

import TbEncoderThroughput :: *;
import TestHelper :: *;
import Types :: *;

module [Module] mkTbEncoderThroughput422(TestHandler_ifc);
    let i_test <- mkEncoderThroughput(1, False, SAMPLING_422);
    return i_test;
endmodule

endpackage

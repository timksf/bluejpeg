package TbEncoderThroughputDiv8;

import TbEncoderThroughput :: *;
import TestHelper :: *;
import Types :: *;

module [Module] mkTbEncoderThroughputDiv8(TestHandler_ifc);
    let i_test <- mkEncoderThroughput(8, False, SAMPLING_444);
    return i_test;
endmodule

endpackage

package TbEncoderThroughputRuntimeDiv8;

import TbEncoderThroughput :: *;
import TestHelper :: *;
import Types :: *;

module [Module] mkTbEncoderThroughputRuntimeDiv8(TestHandler_ifc);
    let i_test <- mkEncoderThroughput(8, False, SAMPLING_RUNTIME);
    return i_test;
endmodule

endpackage

package TestJPEGBitAccuracy422In;

import TestHelper :: *;
import TestJPEGBitAccuracy :: *;
import Types :: *;

//the bit accuracy test, 4:2:2 input
module [Module] mkTestJPEGBitAccuracy422In(TestHandler_ifc);
    TestHandler_ifc i_test <- mkTestCase(SAMPLING_422_IN);
    return i_test;
endmodule

endpackage

package TestJPEGBitAccuracy422;

import TestHelper :: *;
import TestJPEGBitAccuracy :: *;
import Types :: *;

//the bit accuracy test, 4:2:2 from averaged 4:4:4 pixels
module [Module] mkTestJPEGBitAccuracy422(TestHandler_ifc);
    TestHandler_ifc i_test <- mkTestCase(SAMPLING_422);
    return i_test;
endmodule

endpackage

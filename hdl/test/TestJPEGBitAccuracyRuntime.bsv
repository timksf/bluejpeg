package TestJPEGBitAccuracyRuntime;

import TestHelper :: *;
import TestJPEGBitAccuracy :: *;
import Types :: *;

//the bit accuracy test, sampling switched per frame
module [Module] mkTestJPEGBitAccuracyRuntime(TestHandler_ifc);
    TestHandler_ifc i_test <- mkTestCase(SAMPLING_RUNTIME);
    return i_test;
endmodule

endpackage

package TestCamJpegSystemAsync;

import Clocks :: *;

import BlueJPEG :: *;
import BlueJPEGClockCrossing :: *;
import CamJpegSystem :: *;
import TestCamJpegSystem :: *;
import TestHelper :: *;
import UdpPacketizer :: *;

//the camera system test with the encoder behind the clock crossing: periods 10, 16 and 80 model 200, 125 and 25 MHz
module [Module] mkTestCamJpegSystemAsync(TestHandler_ifc);
    Clock                          clk_enc      <- exposeCurrentClock;
    Reset                          rst_enc      <- exposeCurrentReset;
    Clock                          clk_sys      <- mkAbsoluteClock(3, 16);
    Reset                          rst_sys      <- mkAsyncReset(2, rst_enc, clk_sys);
    ClockDividerIfc                i_divider    <- mkClockDivider(8);
    Reset                          rst_dct      <- mkAsyncReset(2, rst_enc, i_divider.slowClock);
    BlueJPEGCfg_t#(640, 12, 12, 8) cfg          =  cam_encoder_cfg(i_divider.slowClock, rst_dct);
    BlueJPEG_ifc                   i_encoder    <- mkBlueJPEG(cfg);
    BlueJPEG_ifc                   i_cdc        <- mkBlueJPEGClockCrossing(clk_enc, rst_enc, i_encoder, clocked_by clk_sys, reset_by rst_sys);
    UdpPacketizer_ifc              i_packetizer <- mkUdpPacketizer(clocked_by clk_sys, reset_by rst_sys);
    CamJpegSystem_ifc#(16)         i_dut        <- mkCamJpegSystem(i_cdc, i_packetizer.sink, cam_yuyv_pixel, cam_yuyv_black, clocked_by clk_sys, reset_by rst_sys);
    TestHandler_ifc                i_test       <- mkCamJpegSystemTest(i_dut, i_packetizer, clocked_by clk_sys, reset_by rst_sys);
    SyncFIFOIfc#(Bool)             f_go         <- mkSyncFIFOFromCC(2, clk_sys);
    SyncBitIfc#(Bit#(1))           i_done       <- mkSyncBit(clk_sys, rst_sys, clk_enc);
    Reg#(Bool)                     rg_started   <- mkReg(False, clocked_by clk_sys, reset_by rst_sys);

    rule r_go;
        f_go.deq;
        i_test.go;
        rg_started <= True;
    endrule

    rule r_done;
        i_done.send(pack(rg_started && i_test.done));
    endrule

    method Action go;
        f_go.enq(True);
    endmethod

    method done = i_done.read == 1;
endmodule

endpackage

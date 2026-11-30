package KV260_CAM_JPEG;

import Clocks :: *;
import Connectable :: *;
import DefaultValue :: *;
import AXI4_Stream :: *;
import Axi4Lite :: *;
import Axi4LiteAddrMap :: *;
import Axi4LiteRegSlice :: *;
import BlueAddrMap :: *;

import BayerGray :: *;
import BlueJPEG :: *;
import CamJpegSystem :: *;
import JpegFrameMem :: *;
import KV260_CAM_Clocks :: *;
import KV260_CAM_JTAG :: *;
import KV260_CAM_Sensor :: *;

(* always_enabled *)
interface KV260_CAM_JPEG_ifc;
    (* prefix = "mipi" *) interface KV260_MIPI_ifc mipi;
endinterface

module [AddrMapCtx_t#(32, Axi4LiteSlaveFab_ifc#(32, 32))] kv260_cam_addr_map#(
        Axi4LiteSlaveFab_ifc#(32, 32) sys,
        Axi4LiteSlaveFab_ifc#(32, 32) jpeg,
        Axi4LiteSlaveFab_ifc#(32, 32) cam,
        Axi4LiteSlaveFab_ifc#(32, 32) frame
    )(Empty);
    addr_map_def("KV260 camera JPEG AXI4-Lite");
    addr_map_target('h00000, 'h1000,  "SYS",   sys);
    addr_map_target('h04000, 'h2000,  "JPEG",  jpeg);
    addr_map_target('h08000, 'h1000,  "CAM",   cam);
    addr_map_target('h80000, 'h80000, "FRAME", frame);
endmodule

//the board logic runs on 125 MHz from a PS clock, the PS itself is configured by the boot firmware
(* no_default_clock, no_default_reset *)
module [Module] mkKV260_CAM_JPEG_Top#(Clock mipi_clk_p, Clock mipi_clk_n)(KV260_CAM_JPEG_ifc);
    KV260_CAM_Clocks_ifc i_clocks <- mkKV260_CAM_Clocks;
    KV260_CAM_JPEG_ifc   i_core   <- mkKV260_CAM_JPEG(mipi_clk_p, mipi_clk_n, clocked_by i_clocks.clk_125, reset_by i_clocks.rst_125);
    return i_core;
endmodule

/*
 * IMX219 (J9) -> DphyRxUsp -> CSI-2 receiver -> Bayer to gray -> frame gate -> BlueJPEG in grayscale -> frame memory.
 *
 * Bus map of the JTAG master: SYS 0x0000 (CamJpegRegs), JPEG 0x4000 (encoder registers), CAM 0x8000 (camera enable,
 * I2C at 0x8080, receiver at 0x8400), FRAME 0x80000 (captured JPEG, its bytes at 0xc0000).
 */
module [Module] mkKV260_CAM_JPEG#(Clock mipi_clk_p, Clock mipi_clk_n)(KV260_CAM_JPEG_ifc);
    Clock                                  clk    <- exposeCurrentClock;
    Reset                                  rst    <- exposeCurrentReset;
    BlueJPEGCfg_t#(1640, 12, 12, 8)        cfg    = cam_gray_encoder_cfg(clk, rst);
    Axi4LiteMasterFab_ifc#(32, 32)         i_jtag <- mkKV260_CAM_JTAG;
    KV260_CAM_Sensor_ifc                   i_cam  <- mkKV260_CAM_Sensor(mipi_clk_p, mipi_clk_n);
    BayerGray_ifc                          i_gray <- mkBayerGray(2048);
    BlueJPEG_ifc                           i_enc  <- mkBlueJPEG(cfg);
    JpegFrameMem_ifc                       i_mem  <- mkJpegFrameMem;
    CamJpegSystem_ifc#(8)                  i_sys  <- mkCamJpegSystem(i_enc, i_mem.sink, cam_gray_pixel, 0);

    mkConnection(i_cam.axis,    i_gray.s_raw);
    mkConnection(i_gray.m_gray, i_sys.s_cam);

    //JTAG-to-AXI master -> address-decoded register bus
    Axi4LiteBusCfg_t cfg_bus = defaultValue;
    cfg_bus.upstream_cut = axi4_lite_slice_request;
    cfg_bus.local_addr   = True;

    AddrMapCollected_t#(4, Axi4LiteSlaveFab_ifc#(32, 32), Empty) addr_map <- collect_addr_map(kv260_cam_addr_map(i_sys.csr, i_sys.jpeg_csr, i_cam.csr, i_mem.csr));
    AddrMapBus_ifc#(4, Axi4LiteSlaveFab_ifc#(32, 32), Empty)     i_bus    <- mkAddrMapBus(cfg_bus, addr_map);

    messageM(doc_addr_map(addr_map).text);
    mkConnection(i_jtag, i_bus.up);

    interface mipi = i_cam.mipi;
endmodule

endpackage

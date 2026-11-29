package PA200T_CAM_JPEG;

import Clocks :: *;
import Connectable :: *;
import DefaultValue :: *;
import GetPut :: *;
import AXI4_Stream :: *;
import Axi4Lite :: *;
import Axi4LiteAddrMap :: *;
import Axi4LiteRegSlice :: *;
import BlueAddrMap :: *;
import BlueJ :: *;
import BlueXilinx :: *;

import BlueJPEG :: *;
import BlueJPEGClockCrossing :: *;
import CamJpegSystem :: *;
import PA200T_CAM_PLL :: *;
import PA200T_CAM_Sensor :: *;
import PA200T_Pads :: *;
import PA200T_UDP_ETH :: *;
import PA200T_UDP_JTAG :: *;
import UdpBoardPins :: *;

(* always_enabled *)
interface PA200T_CAM_JPEG_ifc;
    (* prefix = "" *)
    method Action tms((* port = "TMS" *) Bit#(1) t);
    (* prefix = "" *)
    method Action tdi((* port = "TDI" *) Bit#(1) t);
    (* prefix = "", result = "TDO" *)
    method Bit#(1) tdo;
    (* result = "LED" *)
    method Bit#(2) leds;
    (* result = "mdio_phy_rstn" *)
    method Bit#(1) phy_rstn;
    (* result = "mdio_mdc" *)
    method Bit#(1) mdc;
    (* prefix = "mdio_mdio" *)
    interface Inout#(Bit#(1)) mdio;
    (* prefix = "rgmii" *)
    interface PA200T_UDP_RGMII_ifc rgmii;
    (* prefix = "mipi" *)
    interface PA200T_MIPI_ifc mipi;
endinterface

interface PA200T_CAM_JPEG_Core_ifc;
    method Bit#(1)                 tdo;
    method Bit#(2)                 leds;
    method Bit#(1)                 phy_rstn;
    method Bit#(1)                 mdc;
    interface Inout#(Bit#(1))      mdio;
    interface PA200T_UDP_RGMII_ifc rgmii;
    interface PA200T_MIPI_ifc      mipi;
endinterface

//SYS, MDIO, ETH and JPEG at the offsets of the UDP system, so its host scripts apply
module [AddrMapCtx_t#(32, Axi4LiteSlaveFab_ifc#(32, 32))] pa200t_cam_addr_map#(Axi4LiteSlaveFab_ifc#(32, 32) sys, Axi4LiteSlaveFab_ifc#(32, 32) mdio, Axi4LiteSlaveFab_ifc#(32, 32) eth, Axi4LiteSlaveFab_ifc#(32, 32) jpeg, Axi4LiteSlaveFab_ifc#(32, 32) cam)(Empty);
    addr_map_def("PA200T camera JPEG UDP AXI4-Lite");
    addr_map_target('h0000, 'h1000, "SYS",  sys);
    addr_map_target('h1000, 'h1000, "MDIO", mdio);
    addr_map_target('h2000, 'h1000, "ETH",  eth);
    addr_map_target('h4000, 'h2000, "JPEG", jpeg);
    addr_map_target('h8000, 'h1000, "CAM",  cam);
endmodule

//VGA bitstream: frames up to 640 pixels wide, encoder on the 125 MHz system clock, DCT at 25 MHz
(* no_default_clock *)
module [Module] mkPA200T_CAM_JPEG_Top#(Clock tck, Clock clk_p, Clock clk_n, Clock rgmii_rxc, Clock mipi_clk_p, Clock mipi_clk_n)(PA200T_CAM_JPEG_ifc);
    PA200T_CAM_JPEG_ifc i_top <- mkPA200T_CAM_JPEG_Pins(False, tck, clk_p, clk_n, rgmii_rxc, mipi_clk_p, mipi_clk_n);
    return i_top;
endmodule

//1080p bitstream: frames up to 1920 pixels wide, encoder at 200 MHz behind a clock crossing, DCT at 25 MHz
(* no_default_clock *)
module [Module] mkPA200T_CAM_JPEG_Top1080#(Clock tck, Clock clk_p, Clock clk_n, Clock rgmii_rxc, Clock mipi_clk_p, Clock mipi_clk_n)(PA200T_CAM_JPEG_ifc);
    PA200T_CAM_JPEG_ifc i_top <- mkPA200T_CAM_JPEG_Pins(True, tck, clk_p, clk_n, rgmii_rxc, mipi_clk_p, mipi_clk_n);
    return i_top;
endmodule

module [Module] mkCamEncoderVga#(PA200T_CAM_PLL_ifc pll)(BlueJPEG_ifc);
    BlueJPEGCfg_t#(640, 12, 12, 8) cfg       = cam_encoder_cfg(pll.clk_dct, pll.rst_dct);
    BlueJPEG_ifc                   i_encoder <- mkBlueJPEG(cfg);
    return i_encoder;
endmodule

module [Module] mkCamEncoder1080#(PA200T_CAM_PLL_ifc pll)(BlueJPEG_ifc);
    BlueJPEGCfg_t#(1920, 12, 12, 8) cfg           = cam_encoder_cfg(pll.clk_dct, pll.rst_dct);
    BlueJPEG_ifc                    i_encoder     <- mkBlueJPEG(cfg, clocked_by pll.clk_enc, reset_by pll.rst_enc);
    BlueJPEG_ifc                    i_encoder_cdc <- mkBlueJPEGClockCrossing(pll.clk_enc, pll.rst_enc, i_encoder);
    return i_encoder_cdc;
endmodule

(* no_default_clock, no_default_reset *)
module [Module] mkPA200T_CAM_JPEG_Pins#(Bool hd, Clock tck, Clock clk_p, Clock clk_n, Clock rgmii_rxc, Clock mipi_clk_p, Clock mipi_clk_n)(PA200T_CAM_JPEG_ifc);
    UdpPadIn_ifc             i_tms  <- mkUdpPadIn(tck);
    UdpPadIn_ifc             i_tdi  <- mkUdpPadIn(tck);
    PA200T_CAM_JPEG_Core_ifc i_core <- wrap_diff_clk(mkPA200T_CAM_JPEG_Clocks(hd, tck, rgmii_rxc, mipi_clk_p, mipi_clk_n, i_tms.value, i_tdi.value), clk_p, clk_n);

    method tms      = i_tms.pad;
    method tdi      = i_tdi.pad;
    method tdo      = i_core.tdo;
    method leds     = i_core.leds;
    method phy_rstn = i_core.phy_rstn;
    method mdc      = i_core.mdc;
    interface mdio  = i_core.mdio;
    interface rgmii = i_core.rgmii;
    interface mipi  = i_core.mipi;
endmodule

//takes the 200 MHz board clock, the board logic runs on the PLL's 125 MHz
module [Module] mkPA200T_CAM_JPEG_Clocks#(Bool hd, Clock tck, Clock rgmii_rxc, Clock mipi_clk_p, Clock mipi_clk_n, Bit#(1) tms_in, Bit#(1) tdi_in)(PA200T_CAM_JPEG_Core_ifc);
    Clock                    clk_200  <- exposeCurrentClock;
    PA200T_CAM_PLL_ifc       i_pll    <- mkPA200T_CAM_PLL(clk_200);
    Reset                    rst_jtag <- mkAsyncResetFromCR(2, tck);
    PA200T_CAM_JPEG_Core_ifc i_core   <- mkPA200T_CAM_JPEG(hd, tck, rst_jtag, tms_in, tdi_in, rgmii_rxc, mipi_clk_p, mipi_clk_n, clk_200, i_pll, clocked_by i_pll.clk_125, reset_by i_pll.rst_125);
    return i_core;
endmodule

module mkCamTapInputs#(Bit#(1) tms_in, Bit#(1) tdi_in, JTAGSystem_ifc#(PA200T_UDP_JTAG_ifc) tap)(Empty);
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_inputs;
        tap.tms(tms_in);
        tap.tdi(tdi_in);
    endrule
endmodule

/*
 * OV5640 (J4) -> DphyRx7 -> CSI-2 receiver -> YUV444 unpack -> frame gate -> BlueJPEG -> UDP packetizer -> RGMII.
 *
 * Bus map of the JTAG master: SYS 0x0000 (CamJpegRegs), MDIO 0x1000, ETH 0x2000, JPEG 0x4000 (encoder registers),
 * CAM 0x8000 (sensor reset, SCCB at 0x8080, receiver at 0x8400). The sensor boots from rom/ov5640.hex after
 * configuration. LED0 toggles with every frame sent, LED1 shows the receiver interrupt.
 */
module [Module] mkPA200T_CAM_JPEG#(Bool hd, Clock tck, Reset rst_jtag, Bit#(1) tms_in, Bit#(1) tdi_in, Clock rgmii_rxc, Clock mipi_clk_p, Clock mipi_clk_n, Clock clk_200, PA200T_CAM_PLL_ifc pll)(PA200T_CAM_JPEG_Core_ifc);
    Clock                                clk_sys <- exposeCurrentClock;
    Reset                                rst_sys <- exposeCurrentReset;
    JTAGSystem_ifc#(PA200T_UDP_JTAG_ifc) i_jtag  <- mkPA200T_UDP_JTAG_NATIVE(clk_sys, rst_sys, clocked_by tck, reset_by rst_jtag);
    PA200T_UDP_ETH_ifc                   i_eth   <- mkPA200T_UDP_ETH(pll.clk_125, pll.clk_125_90, rst_sys, rgmii_rxc, clk_200, pll.rst_200);
    PA200T_UDP_MDIO_ifc                  i_mdio  <- mkPA200T_UDP_MDIO;
    PA200T_CAM_Sensor_ifc                i_cam   <- mkPA200T_CAM_Sensor(mipi_clk_p, mipi_clk_n, pll.clk_mclk, clk_200);
    BlueJPEG_ifc                         i_enc   <- hd ? mkCamEncoder1080(pll) : mkCamEncoderVga(pll);
    CamJpegSystem_ifc                    i_sys   <- mkCamJpegSystem(i_enc);

    mkCamTapInputs(tms_in, tdi_in, i_jtag, clocked_by tck, reset_by rst_jtag);

    mkConnection(i_cam.axis,       i_sys.s_cam);
    mkConnection(i_sys.tx_header,  i_eth.tx_header);
    mkConnection(i_sys.tx_payload, i_eth.tx_payload);

    //the endpoint's receive direction is not used, datagrams are dropped
    rule r_rx_header;
        let header <- i_eth.rx_header.get;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_rx_payload;
        i_eth.rx_payload.ptready(True);
    endrule

    //JTAG-to-AXI master -> address-decoded register bus
    Axi4LiteBusCfg_t cfg_bus = defaultValue;
    cfg_bus.upstream_cut = axi4_lite_slice_request;
    cfg_bus.local_addr   = True;

    AddrMapCollected_t#(5, Axi4LiteSlaveFab_ifc#(32, 32), Empty) addr_map <- collect_addr_map(pa200t_cam_addr_map(axi4_lite_slave_fab(i_sys.s_sys_rd, i_sys.s_sys_wr), axi4_lite_slave_fab(i_mdio.s_rd, i_mdio.s_wr), axi4_lite_slave_fab(i_eth.s_rd, i_eth.s_wr), axi4_lite_slave_fab(i_sys.s_jpeg_rd, i_sys.s_jpeg_wr), i_cam.csr));
    AddrMapBus_ifc#(5, Axi4LiteSlaveFab_ifc#(32, 32), Empty)     i_bus    <- mkAddrMapBus(cfg_bus, addr_map);

    messageM(doc_addr_map(addr_map).text);
    mkConnection(axi4_lite_master_fab(i_jtag.device_ifc.m_axil_rd, i_jtag.device_ifc.m_axil_wr), i_bus.up);

    ReadOnly#(Bit#(2)) i_leds     <- pad_out({ pack(i_cam.irq), pack(i_sys.frame_toggle) });
    ReadOnly#(Bit#(1)) i_phy_rstn <- pad_out(pack(i_mdio.phy_rstn));
    ReadOnly#(Bit#(1)) i_mdc      <- pad_out(i_mdio.mdc);

    method tdo      = i_jtag.tdo;
    method leds     = i_leds;
    method phy_rstn = i_phy_rstn;
    method mdc      = i_mdc;
    interface mdio  = i_mdio.mdio;
    interface rgmii = i_eth.rgmii;
    interface mipi  = i_cam.mipi;
endmodule

endpackage

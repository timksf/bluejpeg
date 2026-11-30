package KV260_CAM_Sensor;

import Connectable :: *;
import DefaultValue :: *;
import Vector :: *;
import AXI4_Stream :: *;
import Axi4Lite :: *;
import BlueAXI :: *;
import BlueCSRAXI4LiteAdapter :: *;
import BlueCSRCore :: *;
import BlueI2C :: *;
import BlueMipi :: *;
import BlueXilinx :: *;
import DphyRxUsp :: *;
import TechCells :: *;

typedef 2 CamLanes;

(* always_enabled *)
interface KV260_MIPI_ifc;
    (* prefix = "" *)           method    Action          data((* port = "data_p" *) Bit#(CamLanes) p, (* port = "data_n" *) Bit#(CamLanes) n);
    (* result = "cam_enable" *) method    Bit#(1)         cam_enable;
                                interface Inout#(Bit#(1)) cam_scl;
                                interface Inout#(Bit#(1)) cam_sda;
endinterface

interface CamSensorRegs_ifc;
    method Bool                                          cam_enable;
    method Action                                        lp(Bit#(2) clk, Vector#(CamLanes, Bit#(2)) data);
    method Bool                                          clk_hs_enable;
    method Vector#(CamLanes, Bool)                       hs_enable;
    interface I2CPins_ifc                                i2c;
    interface AXI4_Stream_Wr_Fab#(TMul#(CamLanes, 8), 1) axis;
endinterface

/*
 * Register map of the Raspberry Pi camera connector J9: camera enable, I2C master at 0x80 (bluei2c, 16-bit registers)
 * and the CSI-2 receiver at 0x400 (bluemipi). The camera is behind the I2C switch at 0x74, which takes the last byte
 * of a write as its channel mask.
 */
module [BlueCSRCtx_t#(32, 32)] cam_sensor_regs#(DphyFrontEnd_ifc#(CamLanes) phy)(CamSensorRegs_ifc);
    csr_regmap_def("KV260_CAM", "Raspberry Pi camera on J9");

    csr_reg_def('h00, "CAM_ID", "Map identity");
                     csr_reg_rc('h00, Bit#(32)'('h4d495049), 0, "ID",     "Identity",      "ASCII MIPI.");

    csr_reg_def('h04, "CAM_CTRL", "Camera controls");
    let rg_enable <- csr_reg_rw('h04, False,                 0, "ENABLE", "Camera enable", "Level of the camera's enable pin.");

    //312 cycles per quarter SCL period give 100 kHz at 125 MHz
    I2CSeqConfig_t#(16, 8, 4) cfg_seq = I2CSeqConfig_t { rom: tagged Invalid, writable: False, device: 'h10, tick_cycles: 125000 };
    I2CPins_ifc               i_i2c   <- csr_block('h80, 'h40, "", i2c_csrs(312, cfg_seq));

    //248 taps center the error-free window at 912 Mb/s
    Csi2RxCfg_t cfg_rx = Csi2RxCfg_t {
        lp_filter:  2,
        ms_cycles:  125000,
        axis_depth: 2048,
        taps:       248,
        stats:      True,
        debug:      False
    };
    Csi2RxBlock_ifc#(CamLanes) i_rx <- csr_block('h400, 'h100, "", csi2_rx_block(cfg_rx, phy));

    method cam_enable    = rg_enable;
    method lp            = i_rx.data.lp;
    method clk_hs_enable = i_rx.data.clk_hs_enable;
    method hs_enable     = i_rx.data.hs_enable;

    interface i2c  = i_i2c;
    interface axis = i_rx.data.axis;
endmodule

interface KV260_CAM_Sensor_ifc;
    interface KV260_MIPI_ifc                             mipi;
    interface Axi4LiteSlaveFab_ifc#(32, 32)              csr;
    interface AXI4_Stream_Wr_Fab#(TMul#(CamLanes, 8), 1) axis;     //RAW8 video, two pixels per beat
endinterface

module [Module] mkKV260_CAM_Sensor#(Clock clk_mipi_p, Clock clk_mipi_n)(KV260_CAM_Sensor_ifc);
    DphyRxUsp_ifc#(CamLanes) i_phy <- mkDphyRxUsp(clk_mipi_p, clk_mipi_n);

    //the request is registered before the decode
    BlueCSRAccess_ifc#(32, 32, 0, CamSensorRegs_ifc) i_csrs <- create_blue_csr(cam_sensor_regs(i_phy.fe), True);
    BlueCSR_AXI4Lite_ifc#(32, 32, 0)                 i_axi  <- mkBlueCSRAXI4LiteAdapter(i_csrs.external, 1, 1);
    CamSensorRegs_ifc                                regs   = i_csrs.internal;

    IOBUF_ifc          i_scl    <- iobuf(defaultValue);
    IOBUF_ifc          i_sda    <- iobuf(defaultValue);
    ReadOnly#(Bit#(1)) i_enable <- out_buf(pack(regs.cam_enable));

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lp;
        regs.lp(i_phy.lp_clk, i_phy.lp_data);
        i_phy.hs_enable(regs.clk_hs_enable, regs.hs_enable);
    endrule

    //open drain, a line is pulled low while its out is 0
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_i2c;
        i_scl.o(0);
        i_scl.oe(~regs.i2c.scl_out);
        i_sda.o(0);
        i_sda.oe(~regs.i2c.sda_out);
        regs.i2c.lines(i_scl.i, i_sda.i);
    endrule

    interface KV260_MIPI_ifc mipi;
        method data       = i_phy.data;
        method cam_enable = i_enable;

        interface cam_scl = i_scl.io;
        interface cam_sda = i_sda.io;
    endinterface

    interface csr  = axi4_lite_slave_fab(i_axi.s_rd, i_axi.s_wr);
    interface axis = regs.axis;
endmodule

endpackage

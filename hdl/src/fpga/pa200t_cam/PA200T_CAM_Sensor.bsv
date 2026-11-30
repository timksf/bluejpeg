package PA200T_CAM_Sensor;

import BuildVector :: *;
import Clocks :: *;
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
import DphyRx7 :: *;
import TechCells :: *;

typedef 2 CamLanes;

(* always_enabled *)
interface PA200T_MIPI_ifc;
    (* prefix = "" *)   method    Action          data_hs((* port = "data_hs_p" *) Bit#(2) p, (* port = "data_hs_n" *) Bit#(2) n);
    (* prefix = "" *)   method    Action          lp((* port = "clk_lp_p" *) Bit#(1) clk_p, (* port = "clk_lp_n" *) Bit#(1) clk_n, (* port = "data_lp_p" *) Bit#(2) data_p, (* port = "data_lp_n" *) Bit#(2) data_n);
                        method    Bit#(1)         cam_clk;
                        method    Bit#(1)         cam_reset_n;
                        interface Inout#(Bit#(1)) cam_i2c_scl;
                        interface Inout#(Bit#(1)) cam_i2c_sda;
endinterface

interface CamSensorRegs_ifc;
    method Bool                                          sensor_reset_n;
    method Bool                                          irq;
    interface I2CPins_ifc                                i2c;
    interface AXI4_Stream_Wr_Fab#(TMul#(CamLanes, 8), 1) axis;
endinterface

/*
 * Register map of the OV5640 on J4: sensor reset, the SCCB master with the OV5640 sequences at 0x80
 * (bluei2c, boot sequence from rom/ov5640.hex after reset) and the CSI-2 receiver at 0x400 (bluemipi).
 */
module [BlueCSRCtx_t#(32, 32)] cam_sensor_regs#(DphyFrontEnd_ifc#(CamLanes) phy, Bit#(6) lp)(CamSensorRegs_ifc);
    csr_regmap_def("PA200T_CAM", "OV5640 MIPI CSI-2 camera on J4");

    csr_reg_def('h00, "CAM_ID", "Map identity");
                        csr_reg_rc('h00, Bit#(32)'('h4d495049), 0, "ID",      "Identity",   "ASCII MIPI.");

    csr_reg_def('h04, "CAM_CTRL", "Sensor controls");
    let rg_reset_n   <- csr_reg_rw('h04, True,                  0, "RESET_N", "Sensor run", "Zero holds the sensor in reset, MCLK always runs. Out of reset from configuration, so the boot sequence can set it up.");

    //312 cycles per quarter SCL period give 100 kHz at 125 MHz, DELAY ticks of 1 ms
    I2CSeqConfig_t#(16, 8, 9) cfg_seq = I2CSeqConfig_t { rom: tagged Valid "ov5640.hex", writable: True, device: 'h3c, tick_cycles: 125000 };
    I2CPins_ifc               i_i2c   <- csr_block('h80, 'h40, "", i2c_csrs(312, cfg_seq));

    //13 taps center the error-free window at 111 Mb/s and work up to 667 Mb/s
    Csi2RxCfg_t cfg_rx = Csi2RxCfg_t {
        lp_filter:  2,
        ms_cycles:  125000,
        axis_depth: 2048,
        taps:       13,
        stats:      True,
        debug:      False
    };
    Csi2RxBlock_ifc#(CamLanes) i_rx <- csr_block('h400, 'h100, "", csi2_rx_block(cfg_rx, phy));

    //LP pads {d1_n, d1_p, d0_n, d0_p, clk_n, clk_p}
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lp_in;
        i_rx.data.lp({ lp[1], lp[0] }, vec({ lp[3], lp[2] }, { lp[5], lp[4] }));
    endrule

    method sensor_reset_n = rg_reset_n;
    method irq            = i_rx.irq;
    interface i2c         = i_i2c;
    interface axis        = i_rx.data.axis;
endmodule

interface PA200T_CAM_Sensor_ifc;
    method Bool                                          irq;
    interface PA200T_MIPI_ifc                            mipi;
    interface Axi4LiteSlaveFab_ifc#(32, 32)              csr;
    interface AXI4_Stream_Wr_Fab#(TMul#(CamLanes, 8), 1) axis;     //YUYV video, one pixel of two bytes per beat
endinterface

//runs on the 125 MHz system clock, clk_mclk is forwarded to the sensor and clk_lp_pad is a top-level clock for the LP pads
module [Module] mkPA200T_CAM_Sensor#(Clock clk_mipi_p, Clock clk_mipi_n, Clock clk_mclk, Clock clk_lp_pad)(PA200T_CAM_Sensor_ifc);
    DphyRx7_ifc#(CamLanes) i_phy <- mkDphyRx7(clk_mipi_p, clk_mipi_n);
    InPad_ifc#(6)          i_lp  <- in_pad(clk_lp_pad);

    //the request is registered before the decode, the map is too wide to decode in one 125 MHz cycle
    BlueCSRAccess_ifc#(32, 32, 0, CamSensorRegs_ifc) i_csrs <- create_blue_csr(cam_sensor_regs(i_phy.fe, i_lp.i), True);
    BlueCSR_AXI4Lite_ifc#(32, 32, 0)                 i_axi  <- mkBlueCSRAXI4LiteAdapter(i_csrs.external, 1, 1);
    CamSensorRegs_ifc                                regs   = i_csrs.internal;

    IOBUF_ifc          i_scl     <- iobuf(defaultValue);
    IOBUF_ifc          i_sda     <- iobuf(defaultValue);
    ReadOnly#(Bit#(1)) i_reset_n <- out_buf(pack(regs.sensor_reset_n));

    //MCLK forwarded through an ODDR
    ReadOnly#(Bit#(1)) i_mclk_q  <- clk_out(clk_mclk, clocked_by clk_mclk, reset_by noReset);
    ReadOnly#(Bit#(1)) i_mclk    <- out_buf(i_mclk_q);

    //open drain: a line is pulled low while its out is 0
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_i2c;
        i_scl.o(0);
        i_scl.oe(~regs.i2c.scl_out);
        i_sda.o(0);
        i_sda.oe(~regs.i2c.sda_out);
        regs.i2c.lines(i_scl.i, i_sda.i);
    endrule

    method irq = regs.irq;

    interface PA200T_MIPI_ifc mipi;
        method Action data_hs(p, n);
            i_phy.data(p, n);
        endmethod

        method Action lp(clk_p, clk_n, data_p, data_n);
            i_lp.pad({ data_n[1], data_p[1], data_n[0], data_p[0], clk_n, clk_p });
        endmethod

        method cam_clk        = i_mclk;
        method cam_reset_n    = i_reset_n;
        interface cam_i2c_scl = i_scl.io;
        interface cam_i2c_sda = i_sda.io;
    endinterface

    interface csr  = axi4_lite_slave_fab(i_axi.s_rd, i_axi.s_wr);
    interface axis = regs.axis;
endmodule

endpackage

package PA200T_CAM_Sensor;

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

import PA200T_Pads :: *;

typedef 2 CamLanes;

(* always_ready *)
interface PA200T_MIPI_ifc;
    (* always_enabled, prefix = "" *)
    method Action data_hs((* port = "data_hs_p" *) Bit#(2) p, (* port = "data_hs_n" *) Bit#(2) n);
    (* always_enabled, prefix = "" *)
    method Action lp((* port = "clk_lp_p" *) Bit#(1) clk_p, (* port = "clk_lp_n" *) Bit#(1) clk_n, (* port = "data_lp_p" *) Bit#(2) data_p, (* port = "data_lp_n" *) Bit#(2) data_n);
    method Bit#(1) cam_clk;
    method Bit#(1) cam_reset_n;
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
 * Register map of the OV5640 on J4: sensor reset and LP levels, the SCCB master with the OV5640 sequences at 0x80
 * (bluei2c, boot sequence from rom/ov5640.hex after reset) and the CSI-2 receiver at 0x400 (bluemipi).
 */
module [BlueCSRCtx_t#(32, 32)] cam_sensor_regs#(DphyFrontEnd_ifc#(CamLanes) phy, Bit#(6) lp)(CamSensorRegs_ifc);
    Reg#(Bit#(6)) rg_lp_meta <- mkReg(0);

    csr_regmap_def("PA200T_CAM", "OV5640 MIPI CSI-2 camera on J4");

    csr_reg_def('h00, "CAM_ID", "Map identity");
                        csr_reg_rc('h00, Bit#(32)'('h4d495049), 0, "ID",      "Identity",   "ASCII MIPI.");

    csr_reg_def('h04, "CAM_CTRL", "Sensor controls");
    let rg_reset_n   <- csr_reg_rw('h04, True,                  0, "RESET_N", "Sensor run", "Zero holds the sensor in reset; MCLK always runs. Out of reset from configuration, so the boot sequence can set it up.");

    csr_reg_def('h10, "CAM_LP_STATE", "LP pin levels");
    let rg_lp        <- csr_reg_ro('h10, Bit#(6)'(0),           0, "LEVELS",  "Levels",     "Bits clk_p, clk_n, d0_p, d0_n, d1_p, d1_n from bit 0, sampled at 125 MHz.");

    //312 cycles per quarter SCL period give 100 kHz at 125 MHz, DELAY ticks of 1 ms
    I2CSeqConfig_t#(16, 8, 9) cfg_seq = I2CSeqConfig_t { rom: tagged Valid "ov5640.hex", writable: True, device: 'h3c, tick_cycles: 125000 };
    I2CPins_ifc               i_i2c   <- csr_block('h80, 'h40, "", i2c_csrs(312, cfg_seq));

    //13 taps center the error-free window at 111 Mb/s and work up to 667 Mb/s
    MipiCsi2RxCfg_t                cfg_rx = MipiCsi2RxCfg_t { lp_filter: 2, ms_cycles: 125000, axis_depth: 2048, taps: 13, stats: True, debug: False };
    MipiCsi2RxBlock_ifc#(CamLanes) i_rx   <- csr_block('h400, 'h100, "", mipi_csi2_rx(cfg_rx, phy));

    //LP pads {d1_n, d1_p, d0_n, d0_p, clk_n, clk_p}
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lp_in;
        i_rx.data.lp({ lp[1], lp[0] }, cons({ lp[3], lp[2] }, cons({ lp[5], lp[4] }, nil)));
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_lp_levels;
        rg_lp_meta <= lp;
        rg_lp      <= rg_lp_meta;
    endrule

    method sensor_reset_n = rg_reset_n;
    method irq            = i_rx.irq;
    interface i2c         = i_i2c;
    interface axis        = i_rx.data.axis;
endmodule

interface PA200T_CAM_Sensor_ifc;
    interface PA200T_MIPI_ifc                            mipi;
    interface Axi4LiteSlaveFab_ifc#(32, 32)              csr;
    interface AXI4_Stream_Wr_Fab#(TMul#(CamLanes, 8), 1) axis;     //YUV422 video, one beat of two bytes per pixel
    method Bool                                          irq;
endinterface

//runs on the 125 MHz system clock, clk_cam is twice the MCLK frequency and clk_lp_pad a top-level clock for the LP pads
module [Module] mkPA200T_CAM_Sensor#(Clock clk_mipi_p, Clock clk_mipi_n, Clock clk_cam, Clock clk_lp_pad)(PA200T_CAM_Sensor_ifc);
    DphyRx7_ifc#(CamLanes) i_phy <- mkDphyRx7(clk_mipi_p, clk_mipi_n);
    PadIn_ifc#(6)          i_lp  <- pad_in(clk_lp_pad);

    //the request is registered before the decode, the map is too wide to decode in one 125 MHz cycle
    BlueCSRAccess_ifc#(32, 32, 0, CamSensorRegs_ifc) i_csrs <- create_blue_csr(cam_sensor_regs(i_phy.fe, i_lp.i), True);
    BlueCSR_AXI4Lite_ifc#(32, 32, 0)                 i_axi  <- mkBlueCSRAXI4LiteAdapter(i_csrs.external, 1, 1);
    CamSensorRegs_ifc                                regs   = i_csrs.internal;

    IOBUF_ifc          i_scl     <- iobuf(defaultValue);
    IOBUF_ifc          i_sda     <- iobuf(defaultValue);
    ReadOnly#(Bit#(1)) i_reset_n <- pad_out(pack(regs.sensor_reset_n));

    //MCLK: a toggle in clk_cam, 23.8 MHz
    Reg#(Bit#(1))      rg_mclk   <- mkReg(0, clocked_by clk_cam, reset_by noReset);
    ReadOnly#(Bit#(1)) i_mclk    <- pad_out(rg_mclk, clocked_by clk_cam, reset_by noReset);

    //open drain: a line is pulled low while its out is 0
    (* fire_when_enabled, no_implicit_conditions *)
    rule r_i2c;
        i_scl.o(0);
        i_scl.oe(~regs.i2c.scl_out);
        i_sda.o(0);
        i_sda.oe(~regs.i2c.sda_out);
        regs.i2c.lines(i_scl.i, i_sda.i);
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_mclk;
        rg_mclk <= ~rg_mclk;
    endrule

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
    method irq     = regs.irq;
endmodule

endpackage

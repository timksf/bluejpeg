package PA200T_CAM_PLL;

import Clocks :: *;
import DefaultValue :: *;
import BlueXilinx :: *;

interface PA200T_CAM_PLL_ifc;
    interface Clock clk_125;       //system, receiver control and RGMII GTX clock
    interface Clock clk_125_90;    //RGMII TX clock, shifted by 90 degrees
    interface Clock clk_cam;       //47.6 MHz, twice the camera MCLK
    interface Clock clk_dct;       //25 MHz DCT
    interface Clock clk_enc;       //200 MHz encoder of the split-clock variant
    interface Reset rst_125;
    interface Reset rst_dct;
    interface Reset rst_enc;
    interface Reset rst_200;       //held until the PLL locks, for IDELAYCTRL
endinterface

/*
 * One PLL from the 200 MHz board clock, VCO 1000 MHz. All resets come from one source, the board reset or a lost
 * lock, so both sides of the encoder clock crossing share one reset epoch.
 */
(* no_default_clock *)
module mkPA200T_CAM_PLL#(Clock clk_200)(PA200T_CAM_PLL_ifc);
    PLLE2_ADV_Config cfg = defaultValue;
    cfg.p_CLKIN1_PERIOD   = 5.0;
    cfg.p_CLKFBOUT_MULT   = 5;
    cfg.p_CLKOUT0_DIVIDE  = 8;
    cfg.p_CLKOUT1_DIVIDE  = 8;
    cfg.p_CLKOUT1_PHASE   = 90.0;
    cfg.p_CLKOUT2_DIVIDE  = 21;
    cfg.p_CLKOUT3_DIVIDE  = 40;
    cfg.p_CLKOUT4_DIVIDE  = 5;
    cfg.p_COMPENSATION    = "INTERNAL";
    cfg.p_IS_RST_INVERTED = 1;

    Reset              rst_board        <- exposeCurrentReset;
    ClockWire_ifc      i_feedback       <- clock_wire(clocked_by clk_200);
    PLLE2_ADV_ifc      i_pll            <- plle2_adv(cfg, clk_200, noClock, i_feedback.clk, clk_200, clocked_by clk_200);
    ReadOnly#(Bit#(1)) i_feedback_value <- clock_value(i_pll.clkfbout);
    Clock              clk_gtx          <- bufg_clock(i_pll.clkout0);
    Clock              clk_gtx90        <- bufg_clock(i_pll.clkout1);
    Clock              clk_mclk2        <- bufg_clock(i_pll.clkout2);
    Clock              clk_slow         <- bufg_clock(i_pll.clkout3);
    Clock              clk_fast         <- bufg_clock(i_pll.clkout4);

    ResetWire_ifc i_lock     <- reset_wire(i_pll.locked, clocked_by clk_200, reset_by noReset);
    Reset         rst_source <- mkResetEither(rst_board, i_lock.rst, clocked_by clk_200);
    Reset         rst_gtx    <- mkAsyncReset(4, rst_source, clk_gtx);
    Reset         rst_slow   <- mkAsyncReset(2, rst_source, clk_slow);
    Reset         rst_fast   <- mkAsyncReset(4, rst_source, clk_fast);
    Reset         rst_ref    <- mkAsyncReset(16, rst_source, clk_200);

    rule r_inputs;
        i_feedback.drive(i_feedback_value);
        i_pll.clkinsel(1);
        i_pll.pwrdwn(0);
        i_pll.daddr(0);
        i_pll.den(0);
        i_pll.d_i(0);
        i_pll.dwe(0);
    endrule

    interface clk_125    = clk_gtx;
    interface clk_125_90 = clk_gtx90;
    interface clk_cam    = clk_mclk2;
    interface clk_dct    = clk_slow;
    interface clk_enc    = clk_fast;
    interface rst_125    = rst_gtx;
    interface rst_dct    = rst_slow;
    interface rst_enc    = rst_fast;
    interface rst_200    = rst_ref;
endmodule

endpackage

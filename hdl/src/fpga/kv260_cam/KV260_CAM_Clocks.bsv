package KV260_CAM_Clocks;

import Clocks :: *;
import DefaultValue :: *;

import BlueXilinx :: *;

interface KV260_CAM_Clocks_ifc;
    interface Clock clk_125;
    interface Reset rst_125;       //held until the MMCM locks
endinterface

//125 MHz from PL clock 0 of the PS (100 MHz, set by the boot firmware), VCO 1000 MHz
(* no_default_clock, no_default_reset *)
module mkKV260_CAM_Clocks(KV260_CAM_Clocks_ifc);
    MMCME4_ADV_Config cfg = defaultValue;
    cfg.p_CLKIN1_PERIOD    = 10.0;
    cfg.p_CLKFBOUT_MULT_F  = 10.0;
    cfg.p_CLKOUT0_DIVIDE_F = 8.0;
    cfg.p_COMPENSATION     = "INTERNAL";
    cfg.p_IS_RST_INVERTED  = 1;

    Clock              clk_100    <- ps8_pl_clk;
    MMCME4_ADV_ifc     i_mmcm     <- mmcme4_adv(cfg, clk_100, noClock, clk_100, clk_100, clocked_by clk_100, reset_by noReset);
    ReadOnly#(Bit#(1)) i_feedback <- clock_value(i_mmcm.clkfbout);
    Clock              clk        <- bufg_clock(i_mmcm.clkout0);
    ResetWire_ifc      i_lock     <- reset_wire(i_mmcm.locked, clocked_by clk_100, reset_by noReset);
    Reset              rst        <- mkAsyncReset(4, i_lock.rst, clk);

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_feedback;
        i_mmcm.clkfbin(i_feedback);
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule r_inputs;
        i_mmcm.clkinsel(1);
        i_mmcm.cddcreq(0);
        i_mmcm.pwrdwn(0);
        i_mmcm.daddr(0);
        i_mmcm.den(0);
        i_mmcm.d_i(0);
        i_mmcm.dwe(0);
        i_mmcm.psen(0);
        i_mmcm.psincdec(0);
    endrule

    interface clk_125 = clk;
    interface rst_125 = rst;
endmodule

endpackage

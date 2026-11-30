package KV260_CAM_JTAG;

import Clocks :: *;
import Axi4Lite :: *;
import BlueAXI :: *;
import BlueJ :: *;
import JTAG2AXI :: *;

//AXI4-Lite master on the JTAG user chain USER4
module [Module] mkKV260_CAM_JTAG(Axi4LiteMasterFab_ifc#(32, 32));
    Clock                  clk     <- exposeCurrentClock;
    Reset                  rst     <- exposeCurrentReset;
    BSCANE2_Config         cfg     = BSCANE2_Config { p_DISABLE_JTAG: False, p_JTAG_CHAIN: 4 };
    BSCANE2_ifc            i_bscan <- mkBSCANE2(cfg);
    Clock                  tck     = i_bscan.bscan_tck;
    Reset                  rst_tck <- mkAsyncResetFromCR(2, tck);
    JTAG2AXIL_ifc#(32, 32) i_axil  <- mkJTAG2AXI(clk, rst, clocked_by tck, reset_by rst_tck);

    connect_bscane2_to_target(i_bscan, i_axil.scan);

    return axi4_lite_master_fab(i_axil.m_axil_rd, i_axil.m_axil_wr);
endmodule

endpackage

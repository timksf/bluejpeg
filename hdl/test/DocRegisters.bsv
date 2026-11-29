package DocRegisters;

import BlueCSRCore :: *;
import BlueCSRExport :: *;

import BlueJPEGRegs :: *;
import TestHelper :: *;

//the encoder register map as Markdown, make csr_docs copies it to docs/registers.md
module [Module] mkDocRegisters(TestHandler_ifc);
    RegMapDoc_t#(32) doc     <- doc_blue_csr_markdown(blue_jpeg_csrs);
    Reg#(Bool)       rg_done <- mkReg(False);

    method Action go;
        File fh <- $fopen("registers.md", "w");
        $fwrite(fh, "%s\n", doc.reg_defs);
        $fclose(fh);
        $display("registers.md written");
        rg_done <= True;
    endmethod

    method done = rg_done;
endmodule

endpackage

package CamJpegRegs;

import BlueCSRCore :: *;

import BlueJPEGRegs :: *;
import EncoderUtil :: *;

//byte order of the camera's YUV422 stream, the first byte of a pixel pair first
typedef enum { ORDER_YUYV, ORDER_UYVY, ORDER_YVYU, ORDER_VYUY } CamYuvOrder_t deriving(Bits, Eq, FShow);

interface CamJpegRegs_ifc;
    interface ReadOnly#(Bool)          enable;
    interface ReadOnly#(Bool)          single;
    interface ReadOnly#(CamYuvOrder_t) order;
    interface ReadOnly#(UInt#(16))     width;
    interface ReadOnly#(UInt#(16))     height;
    method Action                      clear_single;
    method Action                      status(Bool passing, Bool filling, Bool encoding);
    method Action                      perf_rst;
    method Action                      frame_in;
    method Action                      frame_enc;
    method Action                      frame_skip;
    method Action                      frame_bad;
    method Action                      frame_sent;
    method Action                      period(Bit#(32) value);
    method Action                      lines(UInt#(16) count, UInt#(16) last_width);
    interface PerfCounter_ifc          in_stalls;
    interface PerfCounter_ifc          out_bytes;
    interface PerfCounter_ifc          packets;
    interface PerfCounter_ifc          enc_cycles;
endinterface

/*
 * Register map of the camera JPEG system. While EN is set, every camera frame that starts while the encoder is idle
 * is encoded, the others are skipped. SINGLE encodes the next frame and clears itself. Clearing EN lets the
 * current frame finish. The frame size must match the encoder's IMSZ, a frame whose lines differ from it is
 * completed with black pixels and counted as bad.
 */
module [BlueCSRCtx_t#(32, 32)] cam_jpeg_regs(CamJpegRegs_ifc);
    PulseWire               pw_single_clear <- mkPulseWire;
    PulseWire               pw_perf_rst     <- mkPulseWire;
    PulseWire               pw_frame_in     <- mkPulseWire;
    PulseWire               pw_frame_enc    <- mkPulseWire;
    PulseWire               pw_frame_skip   <- mkPulseWire;
    PulseWire               pw_frame_bad    <- mkPulseWire;
    PulseWire               pw_frame_sent   <- mkPulseWire;
    Wire#(Maybe#(Bit#(32))) w_period        <- mkDWire(tagged Invalid);

    Maybe#(Bool) single_clear = pw_single_clear ? tagged Valid False : tagged Invalid;

    csr_regmap_def("CamJpeg", "Camera to JPEG to UDP system");

    csr_reg_def('h00, "MIV", "Module ID and version");
                            csr_reg_rc(        'h00, Bit#(12)'('h004),    0,                    "MID",    "Module ID",       "Unique module ID.");
                            csr_reg_rc(        'h00, Bit#(3)'(0),         16,                   "VRS",    "Version",         "Module version.");

    csr_reg_def('h04, "CTRL", "Streaming control");
    let rg_enable        <- csr_reg_rw(        'h04, False,               0,                    "EN",     "Enable",          "Encode every camera frame that starts while the encoder is idle.");
    let rg_single        <- csr_reg_hu(        'h04, False,               1,  single_clear,     "SINGLE", "Single",          "Encode the next camera frame, cleared when the frame is taken.");
    let rg_order         <- csr_reg_rw(        'h04, ORDER_YUYV,          2,                    "ORDER",  "Byte order",      "YUV422 byte order: 0 YUYV, 1 UYVY, 2 YVYU, 3 VYUY.");

    csr_reg_def('h08, "STS", "Frame gate status");
    let rg_passing       <- csr_reg_ro(        'h08, False,               0,                    "PASS",   "Passing",         "Camera pixels pass to the encoder.");
    let rg_filling       <- csr_reg_ro(        'h08, False,               1,                    "FILL",   "Filling",         "The gate completes a bad frame with black pixels.");
    let rg_encoding      <- csr_reg_ro(        'h08, False,               2,                    "ENC",    "Encoding",        "The encoder is busy.");

    csr_reg_def('h0c, "FRMSZ", "Frame size");
    let rg_width         <- csr_reg_rw(        'h0c, UInt#(16)'(640),     0,                    "W",      "Width",           "Pixels per line, even.");
    let rg_height        <- csr_reg_rw(        'h0c, UInt#(16)'(480),     16,                   "H",      "Height",          "Lines per frame, the lines after it are dropped.");

    csr_reg_def('h10, "FRIN", "Camera frame starts");
                            csr_reg_counter_ro('h10, Bit#(32)'(0),        0,  pw_frame_in,      "COUNT",  "Frames in",       "Frame starts on the camera stream since reset.");

    csr_reg_def('h14, "FRENC", "Encoded frames");
                            csr_reg_counter_ro('h14, Bit#(32)'(0),        0,  pw_frame_enc,     "COUNT",  "Frames encoded",  "Camera frames passed to the encoder since reset.");

    csr_reg_def('h18, "FRSKIP", "Skipped frames");
                            csr_reg_counter_ro('h18, Bit#(32)'(0),        0,  pw_frame_skip,    "COUNT",  "Frames skipped",  "Frame starts while enabled but the encoder was not ready.");

    csr_reg_def('h1c, "FRBAD", "Bad frames");
                            csr_reg_counter_ro('h1c, Bit#(32)'(0),        0,  pw_frame_bad,     "COUNT",  "Bad frames",      "Passed frames with a wrong line length or an early frame start.");

    csr_reg_def('h20, "FRSENT", "Sent frames");
                            csr_reg_counter_ro('h20, Bit#(32)'(0),        0,  pw_frame_sent,    "COUNT",  "Frames sent",     "Frames whose final packet reached the UDP endpoint.");

    csr_reg_def('h24, "PERIOD", "Cycles between the last two encoded frame starts");
    let rg_period        <- csr_reg_ho(        'h24, Bit#(32)'(0),        0,  w_period,         "PERIOD", "Frame period",    "Zero until the second frame passes.");

    csr_reg_def('h28, "INSTL", "Input stalls");
    let i_in_stalls      <- perf_counter(      'h28,                          pw_perf_rst,      "INSTL",  "Input stalls",    "Cycles of the last frame with a pixel offered to the encoder but not accepted.");

    csr_reg_def('h2c, "OUTB", "JPEG bytes");
    let i_out_bytes      <- perf_counter(      'h2c,                          pw_perf_rst,      "OUTB",   "JPEG bytes",      "JPEG bytes of the last frame.");

    csr_reg_def('h30, "PKTS", "UDP packets");
    let i_packets        <- perf_counter(      'h30,                          pw_perf_rst,      "PKTS",   "UDP packets",     "UDP packets sent since the last frame start.");

    csr_reg_def('h34, "ENCCYC", "Encoder cycles");
    let i_enc_cycles     <- perf_counter(      'h34,                          pw_perf_rst,      "ENCCYC", "Encoder cycles",  "Cycles from the frame start to the last JPEG byte leaving the encoder, inclusive.");

    csr_reg_def('h38, "LINES", "Last camera frame");
    let rg_lines         <- csr_reg_ro(        'h38, UInt#(16)'(0),       0,                    "LINES",  "Lines",           "Lines of the last camera frame, counted at the next frame start.");
    let rg_last_width    <- csr_reg_ro(        'h38, UInt#(16)'(0),       16,                   "LASTW",  "Last width",      "Pixels of the last camera line.");

    method clear_single = pw_single_clear.send;
    method perf_rst     = pw_perf_rst.send;
    method frame_in     = pw_frame_in.send;
    method frame_enc    = pw_frame_enc.send;
    method frame_skip   = pw_frame_skip.send;
    method frame_bad    = pw_frame_bad.send;
    method frame_sent   = pw_frame_sent.send;

    method Action period(Bit#(32) value);
        w_period <= tagged Valid value;
    endmethod

    method Action status(Bool passing, Bool filling, Bool encoding);
        rg_passing  <= passing;
        rg_filling  <= filling;
        rg_encoding <= encoding;
    endmethod

    method Action lines(UInt#(16) count, UInt#(16) last_width);
        rg_lines      <= count;
        rg_last_width <= last_width;
    endmethod

    interface enable     = reg_to_read_only(rg_enable);
    interface single     = rg_single;
    interface order      = reg_to_read_only(rg_order);
    interface width      = reg_to_read_only(rg_width);
    interface height     = reg_to_read_only(rg_height);
    interface in_stalls  = i_in_stalls;
    interface out_bytes  = i_out_bytes;
    interface packets    = i_packets;
    interface enc_cycles = i_enc_cycles;
endmodule

endpackage

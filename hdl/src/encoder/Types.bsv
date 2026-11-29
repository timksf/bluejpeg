package Types;

import Vector :: *;

import PrintUtil :: *;

typedef struct {
} NumProxy_t#(numeric type w) deriving(Bits, Eq);

typedef struct {
    UInt#(8) r;
    UInt#(8) g;
    UInt#(8) b;
} RGB_t deriving(Bits, Eq, FShow);

typedef struct {
    UInt#(8) y;
    UInt#(8) cb;
    UInt#(8) cr;
} YCbCr_t deriving(Bits, Eq, FShow);

//4:2:2 pixel, c is Cb on even and Cr on odd columns, packs to { c, y } so Y is the first byte on a stream
typedef struct {
    UInt#(8) c;
    UInt#(8) y;
} YC_t deriving(Bits, Eq, FShow);

//chroma sampling of an encoder build, the 4:2:2 line buffers hold 16 instead of 24 bits per pixel
typedef enum {
    SAMPLING_444,       //YCbCr_t pixels, 4:4:4
    SAMPLING_422_IN,    //YC_t pixels already in 4:2:2, 4:2:2
    SAMPLING_422,       //YCbCr_t pixels, chroma pairs averaged, 4:2:2
    SAMPLING_RUNTIME    //YCbCr_t pixels, CTRL.S422 picks 4:4:4 or averaged 4:2:2 per frame, 24-bit line buffers
} Sampling_t deriving(Bits, Eq, FShow);

typedef enum { Luma, Chroma } PixType_t deriving(Bits, Eq, FShow);

//data unit used in encoding process, in JPEG this is parameterized as 8x8
typedef struct {
    Vector#(h, Vector#(w, t)) block;
} DU_t#(type t, numeric type w, numeric type h) deriving(Bits, Eq, FShow);

//coding related types
typedef struct {
    Bit#(4)    run;
    Int#(bits) val;
} ACRun_t#(numeric type bits) deriving(Bits, Eq, FShow);

typedef union tagged {
    Int#(bits) DCDiff;
    void        EOB;
    void        ZRL;
    ACRun_t#(bits) AC;
} RLETag_t#(numeric type bits) deriving(Bits, Eq, FShow);

typedef struct {
    Bit#(32) huffcode;
    Bit#(5)  huffsize;
    Bool     last;
} HuffCode_t deriving(Bits, Eq, FShow);

typedef struct {
    Bit#(16) code;
    Bit#(5)  size;
} HuffTableEntry_t deriving(Bits, Eq, FShow);

//huffman table write command (for runtime table configuration)
typedef enum {
    DC_Luma = 0,
    DC_Chroma = 1,
    AC_Luma = 2,
    AC_Chroma = 3
} HuffTableType_t deriving(Bits, Eq, FShow);

typedef struct {
    HuffTableType_t  table_id;
    Bit#(8)          addr;
    HuffTableEntry_t entry;
} HuffTableWrite_t deriving(Bits, Eq, FShow);

typedef struct {
    PixType_t pt;
    Bit#(6)   idx;
} QuantTableIdx_t deriving(Bits, Eq, FShow);

typedef struct {
    HuffTableType_t htt;
    Bit#(4)         idx;
} HuffBitsIdx_t deriving(Bits, Eq, FShow);

typedef struct {
    HuffTableType_t htt;
    Bit#(8)         idx;
} HuffValIdx_t deriving(Bits, Eq, FShow);

typedef struct {
    PixType_t pt;
    Bit#(4)   idx;
} HuffCodeDCIdx_t deriving(Bits, Eq, FShow);

typedef struct {
    PixType_t pt;
    Bit#(8)   idx;
} HuffCodeACIdx_t deriving(Bits, Eq, FShow);

endpackage
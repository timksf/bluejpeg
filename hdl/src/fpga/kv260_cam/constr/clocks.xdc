# Sourced after synthesis. PL clock 0 is 100 MHz, the boot firmware sets it. JTAG crosses through bsc synchronizers, the
# MIPI HS clock and its byte clock reach the system clock only through SyncBRAMFIFO, SyncReg and SyncBit.
create_clock -period 10.000 -name ps_pl0   [get_pins -hier -filter {REF_NAME == PS8 && REF_PIN_NAME == PLCLK[0]}]
create_clock -period 33.333 -name jtag_tck [get_pins -hier -filter {REF_NAME == BSCANE2 && REF_PIN_NAME == TCK}]

set_clock_groups -asynchronous \
    -group [get_clocks -include_generated_clocks ps_pl0] \
    -group [get_clocks jtag_tck] \
    -group [get_clocks -include_generated_clocks mipi_hs]

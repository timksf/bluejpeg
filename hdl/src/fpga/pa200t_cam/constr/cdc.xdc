# Sourced after synthesis, so primitive names and generated clocks are available.
#
# The PLL clocks (system 125 MHz with its 90 degree copy, MCLK, DCT 25 MHz, encoder 200 MHz) stay in one group:
# the DCT gearboxes rely on the integer ratio, the RGMII TX forwarding on the 90 degree relation. The board clock
# only feeds the PLL, IDELAYCTRL and the LP pad synchronizers, JTAG crosses through bsc synchronizers, and the
# MIPI HS clock with its BUFR byte clock reaches the system clock only through SyncBRAMFIFO, SyncReg and SyncBit.
# rgmii_rxc is left out on purpose: the verilog-ethernet scripts bound its crossings with set_max_delay.

set pll_clocks [get_clocks -of_objects [get_pins -of_objects \
    [get_cells -hier -filter {REF_NAME == PLLE2_ADV}] -filter {REF_PIN_NAME =~ CLKOUT*}]]

set_clock_groups -asynchronous \
    -group [get_clocks clk_200] \
    -group $pll_clocks \
    -group [get_clocks -quiet jtag_tck] \
    -group [get_clocks -quiet -include_generated_clocks mipi_hs]

# Split-clock variant: the encoder bridge between 125 and 200 MHz. The clocks are related, so the Gray pointers
# and status synchronizers get explicit bounds instead of the worst-case edge pair.
set encoder_fifos [get_cells -quiet -hier -filter {NAME =~ *i_encoder_cdc_f_* && REF_NAME =~ SyncFIFO*}]
if {[llength $encoder_fifos] && [llength $encoder_fifos] != 8} { error "Expected eight encoder bridge channels" }
foreach fifo $encoder_fifos {
    set sync_regs [get_cells -quiet -hier -filter "NAME =~ ${fifo}/dSyncReg1_reg* || NAME =~ ${fifo}/dEnqPtr_reg* || NAME =~ ${fifo}/sSyncReg1_reg* || NAME =~ ${fifo}/sDeqPtr_reg*"]
    if {![llength $sync_regs]} { error "Missing FIFO synchronizers in $fifo" }
    set_property ASYNC_REG TRUE $sync_regs
    set_property SHREG_EXTRACT NO $sync_regs
    foreach {source target} {sGEnqPtr dSyncReg1 dGDeqPtr sSyncReg1} {
        set from_regs [get_cells -quiet -hier -filter "NAME =~ ${fifo}/${source}_reg*"]
        set to_regs   [get_cells -quiet -hier -filter "NAME =~ ${fifo}/${target}_reg*"]
        if {![llength $from_regs] || ![llength $to_regs]} { error "Missing Gray pointer in $fifo" }
        set_max_delay -datapath_only 5.0 -from $from_regs -to $to_regs
        set_bus_skew 5.0 -from $from_regs -to $to_regs
    }
    set data_regs [get_cells -quiet -hier -filter "NAME =~ ${fifo}/fifoMem_reg*"]
    set head_regs [get_cells -quiet -hier -filter "NAME =~ ${fifo}/dDoutReg_reg*"]
    if {[llength $data_regs] && [llength $head_regs]} {
        set write_pointer [get_cells -hier -filter "NAME =~ ${fifo}/sGEnqPtr_reg*"]
        set source_clock  [get_clocks -of_objects [get_pins -of_objects $write_pointer -filter {REF_PIN_NAME == C}]]
        if {[llength $source_clock] != 1} { error "Missing source clock for $fifo" }
        set_max_delay -datapath_only 5.0 -from $source_clock -to $head_regs
    }
    set resets [get_pins -quiet -hier -filter "NAME =~ ${fifo}/* && (REF_PIN_NAME == CLR || REF_PIN_NAME == PRE)"]
    if {[llength $resets]} { set_false_path -to $resets }
}

set status_syncs [get_cells -quiet -hier -filter {REF_NAME =~ SyncBit* && (NAME =~ *i_encoder_cdc_i_busy || NAME =~ *i_encoder_cdc_i_irq)}]
#the interrupt synchronizer is removed when the top leaves the encoder interrupt unused
if {[llength $encoder_fifos] && ([llength $status_syncs] < 1 || [llength $status_syncs] > 2)} { error "Expected one or two encoder status synchronizers, found: $status_syncs" }
foreach sync $status_syncs {
    set regs [get_cells -quiet -hier -filter "NAME =~ ${sync}/dSyncReg*"]
    set_property ASYNC_REG TRUE $regs
    set_property SHREG_EXTRACT NO $regs
    set_max_delay -datapath_only 5.0 \
        -from [get_cells -hier -filter "NAME == ${sync}/sSyncReg_reg"] \
        -to [get_cells -hier -filter "NAME == ${sync}/dSyncReg1_reg"]
    set resets [get_pins -quiet -hier -filter "NAME =~ ${sync}/* && (REF_PIN_NAME == CLR || REF_PIN_NAME == PRE)"]
    if {[llength $resets]} { set_false_path -to $resets }
}

# Raspberry Pi camera connector J9: MIPI in bank 66, I2C and enable in bank 45
set_property -dict {PACKAGE_PIN D7 IOSTANDARD MIPI_DPHY_DCI DIFF_TERM_ADV TERM_100} [get_ports CLK_mipi_clk_p]
set_property -dict {PACKAGE_PIN D6 IOSTANDARD MIPI_DPHY_DCI DIFF_TERM_ADV TERM_100} [get_ports CLK_mipi_clk_n]
set_property -dict {PACKAGE_PIN E5 IOSTANDARD MIPI_DPHY_DCI DIFF_TERM_ADV TERM_100} [get_ports {mipi_data_p[0]}]
set_property -dict {PACKAGE_PIN D5 IOSTANDARD MIPI_DPHY_DCI DIFF_TERM_ADV TERM_100} [get_ports {mipi_data_n[0]}]
set_property -dict {PACKAGE_PIN G6 IOSTANDARD MIPI_DPHY_DCI DIFF_TERM_ADV TERM_100} [get_ports {mipi_data_p[1]}]
set_property -dict {PACKAGE_PIN F6 IOSTANDARD MIPI_DPHY_DCI DIFF_TERM_ADV TERM_100} [get_ports {mipi_data_n[1]}]

set_property -dict {PACKAGE_PIN G11 IOSTANDARD LVCMOS33 PULLUP TRUE}           [get_ports mipi_cam_scl]
set_property -dict {PACKAGE_PIN F10 IOSTANDARD LVCMOS33 PULLUP TRUE}           [get_ports mipi_cam_sda]
set_property -dict {PACKAGE_PIN F11 IOSTANDARD LVCMOS33 SLEW SLOW DRIVE 4}     [get_ports mipi_cam_enable]

# 912 Mb/s per lane
create_clock -period 2.193 -name mipi_hs [get_ports CLK_mipi_clk_p]

set_property BITSTREAM.GENERAL.COMPRESS true [current_design]

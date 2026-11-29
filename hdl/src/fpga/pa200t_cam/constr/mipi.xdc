# OV5640 two-lane CSI-2 on J4, bank 13 at VCCO 3.3 V. Pins and standards follow
# PA200T-Starlite/pa200t_starlite_mipi_rx.xdc (XAPP894 receiver circuit), see docs/mipi.md.

# HS inputs: the board has 150 ohm shunts, DIFF_TERM must stay FALSE.
set_property -dict {PACKAGE_PIN V13 IOSTANDARD LVDS_25 DIFF_TERM FALSE} [get_ports {CLK_mipi_clk_p}]
set_property -dict {PACKAGE_PIN V14 IOSTANDARD LVDS_25 DIFF_TERM FALSE} [get_ports {CLK_mipi_clk_n}]
set_property -dict {PACKAGE_PIN W11 IOSTANDARD LVDS_25 DIFF_TERM FALSE} [get_ports {mipi_data_hs_p[0]}]
set_property -dict {PACKAGE_PIN W12 IOSTANDARD LVDS_25 DIFF_TERM FALSE} [get_ports {mipi_data_hs_n[0]}]
set_property -dict {PACKAGE_PIN Y11 IOSTANDARD LVDS_25 DIFF_TERM FALSE} [get_ports {mipi_data_hs_p[1]}]
set_property -dict {PACKAGE_PIN Y12 IOSTANDARD LVDS_25 DIFF_TERM FALSE} [get_ports {mipi_data_hs_n[1]}]

# LP inputs through 100 ohm series resistors, 1.2 V levels against the internal VREF.
set_property INTERNAL_VREF 0.600 [get_iobanks 13]
set_property -dict {PACKAGE_PIN U15  IOSTANDARD HSUL_12} [get_ports {mipi_clk_lp_p}]
set_property -dict {PACKAGE_PIN V15  IOSTANDARD HSUL_12} [get_ports {mipi_clk_lp_n}]
set_property -dict {PACKAGE_PIN V10  IOSTANDARD HSUL_12} [get_ports {mipi_data_lp_p[0]}]
set_property -dict {PACKAGE_PIN W10  IOSTANDARD HSUL_12} [get_ports {mipi_data_lp_n[0]}]
set_property -dict {PACKAGE_PIN AA10 IOSTANDARD HSUL_12} [get_ports {mipi_data_lp_p[1]}]
set_property -dict {PACKAGE_PIN AA11 IOSTANDARD HSUL_12} [get_ports {mipi_data_lp_n[1]}]

# Sensor clock, reset and SCCB; SCL/SDA have external pull-ups and are driven open drain.
set_property -dict {PACKAGE_PIN T14 IOSTANDARD LVCMOS33} [get_ports {mipi_cam_clk}]
set_property -dict {PACKAGE_PIN T15 IOSTANDARD LVCMOS33} [get_ports {mipi_cam_reset_n}]
set_property -dict {PACKAGE_PIN W15 IOSTANDARD LVCMOS33} [get_ports {mipi_cam_i2c_scl}]
set_property -dict {PACKAGE_PIN W16 IOSTANDARD LVCMOS33} [get_ports {mipi_cam_i2c_sda}]

# HS clock up to 400 MHz (800 Mb/s per lane); the BUFR byte clock is derived from it.
create_clock -name mipi_hs -period 2.500 [get_ports {CLK_mipi_clk_p}]

# The data lanes are centered at run time with the IDELAYE2 taps, the rest is asynchronous or static.
set_false_path -from [get_ports {mipi_data_hs_p[*] mipi_data_hs_n[*]}]
set_false_path -from [get_ports {mipi_clk_lp_p mipi_clk_lp_n mipi_data_lp_p[*] mipi_data_lp_n[*]}]
set_false_path -from [get_ports {mipi_cam_i2c_scl mipi_cam_i2c_sda}]
set_false_path -to   [get_ports {mipi_cam_clk mipi_cam_reset_n mipi_cam_i2c_scl mipi_cam_i2c_sda}]

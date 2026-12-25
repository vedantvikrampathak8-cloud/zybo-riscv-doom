# The PS7 IP constrains FCLK0/FCLK1 and Vivado derives the MMCM outputs.
# Everything that crosses between CPU and video goes through 2-flop synchronisers
# or dual-clock block RAM.
set_clock_groups -asynchronous \
  -group [get_clocks clk_fpga_0] \
  -group [get_clocks -of_objects [get_pins {u_mmcm/CLKOUT0 u_mmcm/CLKOUT1}]]
set_false_path -to [get_pins -hierarchical -filter {NAME =~ *rst_s_reg*/PRE}]
set_false_path -from [get_ports {btn[*] sw[*]}]
set_false_path -to   [get_ports {led[*]}]

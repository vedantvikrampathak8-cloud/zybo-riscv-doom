# Source to bitstream in one go.
#
#   vivado -mode batch -source build.tcl -tclargs <board> [cpu_mhz]
#     board    zybo (original) | z7-10 | z7-20
#     cpu_mhz  default 100. If timing fails the script retries at the next lower clock.
#
# From the Vivado GUI Tcl console:  set argv {zybo 100}; source build.tcl
# Results land in vivado/out_<board>/: doom.bit, ps7_init.tcl and the reports.
# Written for Vivado 2017 and later.

set here  [file dirname [file normalize [info script]]]
set board [expr {[info exists argv] && [llength $argv] > 0 ? [lindex $argv 0] : "zybo"}]
set mhz   [expr {[info exists argv] && [llength $argv] > 1 ? [lindex $argv 1] : 100}]
switch -- $board {
  zybo    { set part xc7z010clg400-1; set defs {ZYBO_V1=1} }
  z7-10   { set part xc7z010clg400-1; set defs {} }
  z7-20   { set part xc7z020clg400-1; set defs {} }
  default { error "unknown board '$board': use zybo, z7-10 or z7-20" }
}
source $here/ps_$board.tcl
while 1 {
set prj $here/prj_$board
set out $here/out_$board
file mkdir $out

create_project -force doom $prj -part $part
set_property target_language Verilog [current_project]
add_files -norecurse [glob $here/../rtl/*.sv]
add_files -fileset constrs_1 -norecurse [list $here/pins_$board.xdc $here/timing.xdc]
set_property used_in_synthesis false [get_files timing.xdc]
if {[llength $defs]} { set_property verilog_define $defs [current_fileset] }

# ---- block design: just the Zynq PS with its memory ports brought out -----------
create_bd_design zynq_ps
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7]
set_property -dict $ps_board_cfg $ps
set_property -dict [list \
  CONFIG.PCW_USE_M_AXI_GP0 {0} \
  CONFIG.PCW_USE_S_AXI_HP0 {1} CONFIG.PCW_S_AXI_HP0_DATA_WIDTH {64} \
  CONFIG.PCW_USE_S_AXI_HP1 {1} CONFIG.PCW_S_AXI_HP1_DATA_WIDTH {64} \
  CONFIG.PCW_USE_S_AXI_GP0 {1} \
  CONFIG.PCW_EN_CLK0_PORT {1} CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ $mhz \
  CONFIG.PCW_EN_CLK1_PORT {1} CONFIG.PCW_FPGA1_PERIPHERAL_FREQMHZ {100} \
  CONFIG.PCW_EN_RST0_PORT {1} \
  CONFIG.PCW_GPIO_EMIO_GPIO_ENABLE {1} CONFIG.PCW_GPIO_EMIO_GPIO_IO {1} \
] $ps

apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
  -config {make_external "FIXED_IO, DDR" apply_board_preset "0" Master "Disable" Slave "Disable"} $ps

create_bd_port -dir O -type clk FCLK_CLK0
create_bd_port -dir O -type clk FCLK_CLK1
create_bd_port -dir O -type rst FCLK_RESET0_N
create_bd_port -dir O -from 0 -to 0 cpu_run
connect_bd_net [get_bd_pins ps7/FCLK_CLK0] [get_bd_ports FCLK_CLK0] \
  [get_bd_pins ps7/S_AXI_HP0_ACLK] [get_bd_pins ps7/S_AXI_HP1_ACLK] [get_bd_pins ps7/S_AXI_GP0_ACLK]
connect_bd_net [get_bd_pins ps7/FCLK_CLK1]     [get_bd_ports FCLK_CLK1]
connect_bd_net [get_bd_pins ps7/FCLK_RESET0_N] [get_bd_ports FCLK_RESET0_N]
connect_bd_net [get_bd_pins ps7/GPIO_O]        [get_bd_ports cpu_run]

set hz [get_property CONFIG.FREQ_HZ [get_bd_pins ps7/FCLK_CLK0]]
foreach {name width} {S_AXI_HP0 64 S_AXI_HP1 64 S_AXI_GP0 32} {
  set p [create_bd_intf_port -mode Slave -vlnv xilinx.com:interface:aximm_rtl:1.0 $name]
  set_property -dict [list CONFIG.PROTOCOL {AXI3} CONFIG.DATA_WIDTH $width CONFIG.ADDR_WIDTH {32} \
    CONFIG.ID_WIDTH {6} CONFIG.MAX_BURST_LENGTH {16} CONFIG.HAS_REGION {0} CONFIG.FREQ_HZ $hz] $p
  connect_bd_intf_net $p [get_bd_intf_pins ps7/$name]
}
set_property CONFIG.ASSOCIATED_BUSIF {S_AXI_HP0:S_AXI_HP1:S_AXI_GP0} [get_bd_ports FCLK_CLK0]
assign_bd_address
validate_bd_design
save_bd_design

set bd [get_files zynq_ps.bd]
set_property synth_checkpoint_mode None $bd
generate_target all $bd
add_files -norecurse [make_wrapper -files $bd -top]

# ---- implementation ---------------------------------------------------------------
set_property top zybo_top [current_fileset]
set_property generic "CPU_HZ=$hz" [current_fileset]
update_compile_order -fileset sources_1
set_property strategy Performance_ExplorePostRoutePhysOpt [get_runs impl_1]
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
  error "build failed, see $prj/doom.runs/synth_1/runme.log and impl_1/runme.log"
}

# ---- collect results -----------------------------------------------------------------
proc find_file {dir name} {
  foreach f [glob -nocomplain -directory $dir $name] { return $f }
  foreach d [glob -nocomplain -type d -directory $dir *] {
    set r [find_file $d $name]
    if {$r ne ""} { return $r }
  }
  return ""
}
file copy -force $prj/doom.runs/impl_1/zybo_top.bit $out/doom.bit
file copy -force [find_file $prj ps7_init.tcl] $out/ps7_init.tcl
open_run impl_1
report_timing_summary -file $out/timing.rpt
report_utilization    -file $out/utilization.rpt
set wns [get_property STATS.WNS [get_runs impl_1]]
puts "=================================================================="
puts " board $board, CPU at [expr {$hz / 1e6}] MHz, worst setup slack $wns ns"
if {$wns >= 0} { break }
file delete $out/doom.bit
# next clock the PS can make (1000 MHz / n) that this result says is reachable
set n [expr {int(ceil(1000.0 / $mhz - $wns))}]
if {$n <= round(1e9 / $hz)} { incr n }
if {$n > 20} { error "timing is far off, see $out/timing.rpt" }
set mhz [format %.3f [expr {1000.0 / $n}]]
puts " timing failed, building again at $mhz MHz"
puts "=================================================================="
close_design
close_project
}
puts " timing met: $out/doom.bit is ready"
puts "=================================================================="

# Load the bitstream, Doom and the WAD over JTAG and start the RISC-V core.
#
#   xsdb run.tcl <board> [path/to/doom1.wad] [path/to/doom.bin]
#
# Nothing is stored on the board. xsdb comes with Xilinx SDK (2017) or Vitis.
# Set the boot jumper to JTAG.
if {[llength $argv] < 1} { puts "usage: xsdb run.tcl <zybo|z7-10|z7-20> \[wad\] \[doom.bin\]"; exit 1 }
set here  [file dirname [file normalize [info script]]]
set board [lindex $argv 0]
set wad   [expr {[llength $argv] > 1 ? [lindex $argv 1] : "$here/../DOOM1.WAD"}]
set bin   [expr {[llength $argv] > 2 ? [lindex $argv 2] : "$here/../sw/doom.bin"}]
set out   $here/out_$board
foreach f [list $out/doom.bit $out/ps7_init.tcl $bin $wad] {
  if {![file exists $f]} { puts "missing file: $f"; exit 1 }
}

# The USB server needs a few seconds to scan the board after it starts or after a reset.
proc pick {filter} {
  for {set i 0} {$i < 20} {incr i} {
    if {![catch {targets -set -nocase -filter $filter}]} { return }
    if {$i == 0} { puts "looking for the board..." }
    after 1000
  }
  set chain ""
  catch {set chain [jtag targets]}
  puts ""
  if {[string trim $chain] eq ""} {
    puts "NO BOARD FOUND: the PC does not see the USB cable of the board."
    puts " - use the USB port marked PROG UART, and a cable that carries data (not charge-only)"
    puts " - close Vivado's Hardware Manager if it is open"
    puts " - if it still fails, install the cable driver:"
    puts "   <Vivado folder>\\data\\xicom\\cable_drivers\\nt64\\digilent\\install_digilent.exe"
  } else {
    puts "The cable is found, but not the chip ($filter). This is what the PC sees:"
    puts $chain
    puts " - power switch on? boot jumper JP5 on JTAG? Switch the board off and on, then try again."
  }
  exit 1
}

connect
catch {configparams force-mem-access 1}
pick {name =~ "APU*"}
rst -system
after 2000
pick {name =~ "xc7z*"}
puts "programming the FPGA"
fpga -file $out/doom.bit

pick {name =~ "*A9*#0"}
rst -processor
source $out/ps7_init.tcl
ps7_init
ps7_post_config

puts "loading [file tail $bin] and [file tail $wad]"
dow -data $bin 0x10000000
dow -data $wad 0x12000000
set magic [mrd -value 0x12000000]
if {$magic != 0x44415749} { puts [format "WAD did not read back correctly (%08x): DDR or file problem" $magic]; exit 1 }

# EMIO GPIO 0 high releases the RISC-V core
mwr 0xE000A284 1
mwr 0xE000A288 1
mwr 0xE000A048 1
puts "Doom is running. Console: USB serial port at 115200 8N1"
exit 0

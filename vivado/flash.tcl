# Write Doom to the board's own flash over USB, so it starts at power-on.
#   xsdb flash.tcl <zybo|z7-10|z7-20> [wad]        (boot jumper on JTAG)
set here  [file dirname [file normalize [info script]]]
set board [lindex $argv 0]
set wad   [expr {[llength $argv] > 1 ? [lindex $argv 1] : "$here/../DOOM1.WAD"}]
set image_lib 1
source $here/image.tcl
set img  [make_image $here $board $wad]
set boot $here/../boot/[expr {$board eq "zybo" ? "zybo" : "z7"}]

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
after 1000
pick {name =~ "*A9*#0"}
if {[mrd -force -value 0xF800025C] & 7} {
  puts "The boot jumper (JP5) is not on JTAG. Move it, power the board off and on, and run this again."
  exit 1
}
rst -processor
puts "setting up memory"
dow -data $boot/spl.bin 0x0
rwr pc 0
con
after 1500
stop
puts "sending the image over USB"
dow -data $img 0x08000000
mwr 0x07FFFFF8 [file size $img]
mwr 0x07FFFFFC 0x464C5348
dow $boot/u-boot.elf
con
puts "writing flash, this takes about a minute"
set state 0
for {set i 0} {$i < 150} {incr i} {
  after 2000
  catch {stop}
  set state [mrd -value 0x07FFFFFC]
  catch {con}
  if {$state == 0x444F4E45 || $state == 0x4641494C} { break }
}
if {$state == 0x444F4E45} {
  puts "FLASH OK. Doom is starting now. To boot without the PC: power off, jumper to QSPI, power on."
  exit 0
}
puts "FLASH FAILED. The serial port (115200 8N1) shows the reason."
exit 1

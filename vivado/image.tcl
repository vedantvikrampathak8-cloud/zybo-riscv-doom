# Pack boot loader, bitstream, Doom and the WAD into one flash image.
#   vivado -mode batch -source image.tcl -tclargs <board> [wad]
# Runs in any Tcl 8.5+ (Vivado, xsdb or tclsh).

proc slurp {f} { set h [open $f rb]; set d [read $h]; close $h; return $d }

# Divider value for FPGAn_CLK_CTRL that gives the clock the bitstream was built for.
# The boot loader runs the IO PLL at 1000 MHz on all three boards.
proc clk_reg {ps7 xtal reg} {
  if {![regexp -nocase {mask_write 0XF8000108 0x0007F000 0x([0-9A-F]+)} $ps7 -> fb]} { error "no IO PLL setting in ps7_init.tcl" }
  if {![regexp -nocase "mask_write 0X$reg 0x\[0-9A-F\]+ 0x(\[0-9A-F\]+)" $ps7 -> v]} { error "no $reg setting in ps7_init.tcl" }
  scan $fb %x fb; scan $v %x v
  if {($v >> 4) & 3} { error "clock $reg does not come from the IO PLL" }
  set mhz [expr {$xtal * ($fb >> 12) / double((($v >> 8) & 63) * (($v >> 20) & 63))}]
  set d [expr {int(1000.0 / $mhz + 0.5)}]
  if {abs(1000.0 / $d - $mhz) > 0.2} { error [format "cannot make %.2f MHz from 1000 MHz" $mhz] }
  return [list [format 0x%08X [expr {(1 << 20) | ($d << 8)}]] [expr {1000.0 / $d}]]
}

proc make_image {here board wad} {
  set out  $here/out_$board
  set boot $here/../boot/[expr {$board eq "zybo" ? "zybo" : "z7"}]
  set xtal [expr {$board eq "zybo" ? 50.0 : 100.0 / 3}]
  foreach f [list $out/doom.bit $out/ps7_init.tcl $boot/BOOT.BIN $boot/u-boot.img $here/../sw/doom.bin $wad] {
    if {![file exists $f]} { error "missing file: $f" }
  }
  set spl [slurp $boot/BOOT.BIN];     set ub  [slurp $boot/u-boot.img]
  set bit [slurp $out/doom.bit];      set app [slurp $here/../sw/doom.bin]
  set iwad [slurp $wad]
  if {[string range $iwad 0 3] ne "IWAD"} { error "$wad is not an IWAD" }
  if {[string length $spl] > 0x100000 || [string length $ub] > 0x100000} { error "boot loader too large" }

  set ps7 [slurp $out/ps7_init.tcl]
  lassign [clk_reg $ps7 $xtal F8000170] clk0 mhz0
  lassign [clk_reg $ps7 $xtal F8000180] clk1 mhz1

  # 64 KB aligned: the flash erases in 64 KB sectors
  set txt "clk0=$clk0\nclk1=$clk1\n"
  set pos 0x210000
  foreach {n data} [list bit $bit app $app wad $iwad] {
    set off($n) [expr {$pos}]
    append txt [format "%s_off=0x%x\n%s_len=0x%x\n" $n $off($n) $n [string length $data]]
    set pos [expr {($off($n) + [string length $data] + 0xFFFF) & ~0xFFFF}]
  }
  if {$pos > 0x1000000} { error "image is [expr {$pos / 1048576.0}] MB, the flash holds 16 MB: use a smaller WAD" }

  set img [open $out/doom_flash.img wb]
  puts -nonewline $img $spl
  foreach {o d} [list 0x100000 $ub 0x200000 $txt $off(bit) $bit $off(app) $app $off(wad) $iwad] {
    puts -nonewline $img [string repeat \xFF [expr {$o - [tell $img]}]]
    puts -nonewline $img $d
    if {$o == 0x200000} { puts -nonewline $img \0 }
  }
  puts -nonewline $img [string repeat \xFF [expr {$pos - [tell $img]}]]
  close $img

  # The same thing as files for a FAT32 microSD card
  file mkdir $out/sdcard
  file copy -force $boot/BOOT.BIN $boot/u-boot.img $out/sdcard/
  file copy -force $out/doom_flash.img $out/sdcard/DOOM.IMG
  puts [format "image: %.1f of 16 MB, CPU %.1f MHz, video clock %.1f MHz" [expr {$pos / 1048576.0}] $mhz0 $mhz1]
  return $out/doom_flash.img
}

if {![info exists image_lib]} {
  set here [file dirname [file normalize [info script]]]
  if {[llength $argv] < 1} { error "usage: image.tcl <zybo|z7-10|z7-20> \[wad\]" }
  make_image $here [lindex $argv 0] [expr {[llength $argv] > 1 ? [lindex $argv 1] : "$here/../DOOM1.WAD"}]
}

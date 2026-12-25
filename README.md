# Doom on a RISC-V processor, on a Zybo

[![tests](https://github.com/vedantvikrampathak8-cloud/zybo-riscv-doom/actions/workflows/test.yml/badge.svg)](https://github.com/vedantvikrampathak8-cloud/zybo-riscv-doom/actions/workflows/test.yml)

A pipelined RV32IM processor in SystemVerilog, with caches, branch prediction and HDMI output. It runs Doom on a
Digilent Zybo at 100 MHz, with a laptop's keyboard and mouse as the controller.

<p align="center"><img src="docs/img/board.gif" width="720" alt="The Zybo board on a desk, then the monitor next to it showing Doom being played"></p>
<p align="center">
<img src="docs/img/zybo.jpg" height="250" alt="Zybo board running the design">
<img src="docs/img/monitor.jpg" height="250" alt="Monitor connected to the board, showing Doom">
</p>

## Results

Zybo (Zynq-7010, xc7z010clg400-1), Vivado 2017.4. The numbers cover the whole design: core, caches, video and HDMI.

| | Used | Available | |
|---|---|---|---|
| LUTs | 2,822 | 17,600 | 16% |
| Registers | 2,081 | 35,200 | 6% |
| Block RAM | 46.5 | 60 | 77.5% |
| DSPs | 4 | 80 | 5% |

- **Timing:** met at 100 MHz with 0.423 ns to spare
- **Speed:** 34 to 37 frames per second in Doom's demo 3, measured in RTL simulation. In normal play the game caps itself at 35
- **Checked against a reference model:** 137 million random instructions and 403 million instructions of Doom, no mismatch

## How it works

![Block diagram](docs/img/architecture.svg)

- **Core:** 5 stages, in order, forwarding, 512-entry branch target buffer, multiply and divide, machine-mode traps, timer interrupt
- **Caches:** 16 KB for instructions, 32 KB write-back for data, each with its own 64-bit AXI port to DDR
- **Video:** double-buffered 320x200 with a 256-colour palette, scaled to 640x480, tear-free page flips
- **Software:** the game code is unmodified; the port is under 500 lines of C, most of it in [`sw/main.c`](sw/main.c)

The Zynq's ARM core is used only to load and start. It runs no part of the game.

More detail: [architecture](docs/architecture.md) and [how it was verified](docs/verification.md), including the bugs that
testing found and nine that were planted on purpose.

## Run it on a board

You need a Zybo, an HDMI monitor, Vivado 2017 or later with Xilinx SDK or Vitis, and Python 3. The scripts also support the
Zybo Z7-10 (builds and meets timing, not run on a board yet) and Z7-20 (not built yet).

1. Get `DOOM1.WAD`, the free shareware version 1.9, for example
   [from here](https://raw.githubusercontent.com/nneonneo/universal-doom/main/DOOM1.WAD), and put it next to `doom.bat`.
   Its MD5 is `f0cefca49926d00903cf57551d901abe`.
2. Set the boot jumper JP5 to **JTAG**. Connect USB to **PROG UART** and the monitor to HDMI (on a
   Z7, the port marked **HDMI TX**). Switch the board on.
3. Start **`doom.bat`**, pick the board, press Enter.

The first start builds the FPGA design, which takes 10 to 40 minutes. If timing fails, it builds again at the next lower clock.
`doom.bat` can also write everything to the board's flash, so Doom starts at power-on without a PC. That replaces what is in
the flash. A third option prepares a microSD card.

| Keyboard | | Mouse | |
|---|---|---|---|
| W A S D or arrows | move | move | turn |
| Shift | run | left click | fire |
| Ctrl | fire | right click | open, use |
| E or Space | open, use | wheel | change weapon |
| 1 to 7 | weapons | F12 | free the mouse |

The four buttons on the board work too: left, forward, right and fire with SW0 down; Esc, back, use and Enter with SW0 up.
SW3 up prints the frame rate.

<details>
<summary>Linux, or step by step</summary>

    cd vivado
    vivado -mode batch -source build.tcl -tclargs zybo      # zybo, z7-10 or z7-20
    xsdb run.tcl zybo                                       # run once
    xsdb flash.tcl zybo                                     # or store it on the board
    python3 ../tools/doom_keys.py

</details>

<details>
<summary>If something goes wrong</summary>

| Symptom | Look at |
|---|---|
| `NO BOARD FOUND` | the USB cable (many only charge), the power switch, the cable driver |
| Vivado or xsdb not found | run `settings64.bat` of Vivado and SDK in a command window and start `doom.bat` from there |
| The build failed | the last lines of `vivado\build_<board>.log` |
| `*** trap: ...` and all LEDs on | timing first: `vivado\out_<board>\timing.rpt` |
| No picture | the right board chosen in `doom.bat`? On a Z7: HDMI **TX**, not RX. The output is 640x480 at 59.5 Hz |

</details>

## Run the tests

On Ubuntu 24.04, no board needed:

    sudo apt install verilator iverilog gcc-riscv64-unknown-elf picolibc-riscv64-unknown-elf
    make -C sim test

With the WAD you can also boot Doom on the simulated chip and save what a monitor would show:

    cd sim && mkdir -p out && ./obj/Vsoc -bin ../sw/doom.bin -wad ../DOOM1.WAD -max 400000000 -frames out/f -every 15

<p align="center"><img src="docs/img/gameplay.gif" width="480" alt="Doom demo captured from the simulated chip"></p>
<p align="center"><sub>Not a screen recording: the pixels leaving the simulated chip's video output.</sub></p>

## What is where

| | |
|---|---|
| [`rtl/`](rtl) | the processor, caches, video and Zybo top level, about 1,700 lines |
| [`sim/`](sim) | testbench, reference model, random program generator |
| [`sw/`](sw) | Doom and its port to this chip |
| [`vivado/`](vivado) | build, load and flash scripts, pins |
| [`tools/`](tools) | keyboard and mouse for the PC side |
| [`boot/`](boot) | prebuilt U-Boot for starting from flash or microSD |

## Limits

No sound. Savegames live in RAM and are lost at power-off.

## Earlier cores

[Single-cycle](https://github.com/vedantvikrampathak8-cloud/SingleCycleProcessor),
[multicycle](https://github.com/vedantvikrampathak8-cloud/multiCycleProcessor) and
[5-stage pipelined](https://github.com/vedantvikrampathak8-cloud/pipelined) RV32I. This one is a separate design.

## Licence

GPL-2.0, like the game it runs. Third-party parts are listed in [THIRD_PARTY.md](THIRD_PARTY.md). Doom is a trademark of
id Software; the game data is not included.

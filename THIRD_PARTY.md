# Third-party parts

| Part | Where | Licence | Source |
|---|---|---|---|
| Doom (doomgeneric) | `sw/doom`, linked into `sw/doom.bin` | GPL-2.0 | [ozkl/doomgeneric](https://github.com/ozkl/doomgeneric) at `e257a0952706`. Sources are unmodified; the port is in `sw/main.c`, `syscalls.c` and `w_file_mem.c` |
| U-Boot | `boot/zybo`, `boot/z7` (prebuilt) | GPL-2.0-or-later | [u-boot/u-boot](https://github.com/u-boot/u-boot) at `af98660d5964`. `boot/build_uboot.sh` rebuilds the files from that source |
| pySerial 3.5 | `tools/lib/serial` | BSD-3-Clause | [pyserial/pyserial](https://github.com/pyserial/pyserial), licence text in `tools/lib` |
| Zybo pin maps and PS7 presets | `vivado/pins_*.xdc`, `vivado/ps_*.tcl` | MIT, Copyright (c) 2017, 2021 Digilent, Inc. | [digilent-xdc](https://github.com/Digilent/digilent-xdc), [vivado-boards](https://github.com/Digilent/vivado-boards) |

`DOOM1.WAD` is copyright id Software and is not part of this repository.
The official ISA tests ([riscv-software-src/riscv-tests](https://github.com/riscv-software-src/riscv-tests)) are fetched when the tests run.

## MIT licence text for the Digilent files

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

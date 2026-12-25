# Architecture

![Block diagram](img/architecture.svg)

## Pipeline

Five stages, in order, one instruction per cycle at best.

| Stage | Work |
|---|---|
| **F** fetch | I-cache and branch target buffer (BTB) outputs arrive together. The instruction goes into a 4-entry fetch queue |
| **D** decode | Decode, register read, hazard check, branch target adder. Forwarding choices are made here and registered |
| **X** execute | Forwarding muxes, ALU, branch decision, data address |
| **M** memory | D-cache hit check and load alignment, multiply, divide, CSRs, traps, uncached I/O |
| **W** write back | Register file write |

Choices that mattered:

- **The fetch queue separates the front from the back.** A D-cache miss freezes X, M and W, but its stall signal never
  reaches the fetch address path. That keeps the longest wire in the design short.
- **The branch condition stays out of the next-address mux.** On a mispredict, the prediction bit alone says where to go: a
  branch predicted taken falls through, one predicted not taken goes to its target. The comparator only decides *whether*
  to redirect. With the open-source place and route tools this change alone moved the design from 71 to 86 MHz.
- **Two branches can share a BTB entry.** If a branch is predicted taken to the wrong target, the core drops the entry and
  replays the branch, so correctness never depends on the tag being long enough.
- **Traps are taken in M.** Interrupts are attached to an instruction in D and then follow the same path as an exception.

| Event | Cost in cycles |
|---|---|
| Correctly predicted branch, taken or not | 0 |
| Mispredicted branch | 3 |
| Use of a load result in the next instruction | 1 |
| `mul`, `mulh*` | 1 extra |
| `div`, `rem` | 10, 18, 26 or 34 extra, depending on the size of the dividend |

## Memory

| | Size | Organisation |
|---|---|---|
| I-cache | 16 KB | direct mapped, 32-byte lines |
| D-cache | 32 KB | direct mapped, 32-byte lines, write-back, write-allocate |

- Each cache has its own 64-bit AXI port to the Zynq's DDR controller.
- A dirty line is copied into a one-line victim buffer and written back in the background, so a miss costs only the
  refill. A miss on the very line still in that buffer waits for the write to finish.
- A store followed by a load of the same word is bypassed, since block RAM returns the old value in that cycle.
- `fence.i` writes back every dirty line and then empties the I-cache.

## Address map

| Address | What |
|---|---|
| `0x0000_0000` to `0x3FFF_FFFF` | DDR, cached. Program at `0x1000_0000`, data at `0x1020_0000`, WAD at `0x1200_0000` |
| `0x4000_0000`, `0x4001_0000` | two framebuffer pages, 320x200, 8 bits per pixel, write only |
| `0x4010_0000` | palette, 256 entries of `0x00RRGGBB` |
| `0x4020_0000` | page flip, vblank counter, buttons, LEDs, microsecond timer and compare |
| `0xE000_1000` | the Zynq's UART, uncached |

Stores to the on-chip region are posted and take one cycle, so copying a frame to the screen does not wait on anything.

## Video

The game draws into cached DDR and copies the finished frame into the hidden page. The page flip happens during vertical
blanking, so there is no tearing. Scan-out doubles pixels horizontally and stretches 200 lines to 480 in a 5:12 pattern,
which gives the 4:3 picture the game was drawn for. The output is DVI over the HDMI connector at 640x480, 59.5 Hz.

## Software

- `sw/main.c` is the port: video, time, input and the trap handler. The game sources in `sw/doom` are unmodified.
- The WAD is used in place from DDR. Nothing is copied when its lumps are word aligned, as they are in the id WADs.
- Misaligned loads and stores trap and are emulated.
- A 2 ms timer interrupt empties the UART, so no key press is lost while a level loads.
- Savegames and settings go to a small RAM file system.

## Starting from flash

`boot/` holds U-Boot builds with one fixed job: read the bitstream, Doom and the WAD from the 16 MB flash (or a microSD card),
configure the FPGA, set the clocks, release the RISC-V core and put the ARM to sleep. `vivado/image.tcl` packs the image and
`vivado/flash.tcl` writes and verifies it over USB.

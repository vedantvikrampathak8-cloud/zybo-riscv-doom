# Verification

The testbench (`sim/tb.cpp`) runs the RTL in Verilator next to a small reference model (`sim/iss.h`). The model has its own
memory. After every retired instruction the program counter, the destination register and its value must match, and after every
trap the trap registers must match too. A cache that returns one stale byte fails at the load that sees it.

| Test | What it covers | Result |
|---|---|---|
| Official `rv32ui`, `rv32um`, `rv32mi` tests | every instruction, CSRs, exceptions, 3 memory timings each | 62 of 63 pass |
| Random programs (`sim/fuzz.py`) | hazards, cache aliasing, branch prediction, traps and timer interrupts at random points, random memory delays | 800 programs, 137 million instructions, no mismatch |
| Doom, played by a script | keyboard and mouse input, menus, a level | 403 million instructions, no mismatch |
| TMDS encoder | encode, decode as a monitor does, check DC balance | 320,000 pixels, no error |
| Flash and microSD start | whole boot chain in QEMU, memory compared byte by byte. The FPGA configuration step is stubbed | pass |
| Real board | Zybo, Vivado 2017.4 build, played with keyboard and mouse | runs, see the [video](img/board.mp4) |

The remaining official test, `rv32ui-ma_data`, expects misaligned accesses to finish in hardware. This core traps on them by
design and software emulates them.

`make -C sim test` runs everything that does not need the game data. The same tests run on every push.

## Testing the tests

Nine bugs were planted in the RTL on purpose, one at a time.

| Planted bug | Found by |
|---|---|
| store-to-load bypass removed | random programs |
| dirty bit never set | random programs |
| one forwarding path removed | random programs |
| `mulhsu` treated as `mulh` | random programs |
| missing stall after `mul` | random programs |
| wrong return address after an interrupt | random programs |
| `fence.i` does not empty the I-cache | official ISA tests |
| refill does not wait for a line still being written back | **nothing at first** |
| replayed branch is not cancelled | **nothing at first** |

The last two got through, which showed what the tests never reached. The memory model now delays writes as long as the bus
allows, and the random programs place branches exactly 1 MB apart so that they share predictor entries. Both planted bugs are
caught now.

## Real bugs found

1. **Wrong-path instruction survives a flush.** A load or multiply that shares a predictor entry with a branch 1 MB away can be
   predicted as a jump. The redirect that repairs this lasts one cycle. If the load is also stalling the pipeline in that
   cycle, the wrong instruction behind it was not cancelled. The improved random programs found it on their first run. Doom is
   smaller than 1 MB and would never have shown it.
2. **`mtval` after a misaligned `jalr`** kept bit 0 of the target. The official tests found this one. The reference model had
   the same mistake, so comparing against it could not have.

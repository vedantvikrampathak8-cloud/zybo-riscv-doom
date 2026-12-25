#!/bin/bash
# usage: run_isa.sh [riscv-tests checkout]
# Official rv32ui/um/mi tests in lockstep with the reference model, 3 memory timings each.
# Fetches the tests into ./riscv-tests when no checkout is given.
T=${1:+$(realpath "$1")}
cd "$(dirname "$0")"
T=${T:-riscv-tests}
if [ ! -d "$T/isa" ]; then
  git clone -q https://github.com/riscv-software-src/riscv-tests "$T" && git -C "$T" checkout -q d11abcf43810c3f3abcb3e033d4b7de165cd07e7 &&
  git -C "$T" submodule update -q --init || exit 1
fi
# ma_data needs misaligned accesses to complete. This core traps instead and software emulates them.
EXPECTED="rv32ui-ma_data"
pass=0; fail=0; mkdir -p tests/bin
for s in $T/isa/rv32ui/*.S $T/isa/rv32um/*.S $T/isa/rv32mi/{csr,mcsr,scall,sbreak,illegal,ma_addr,ma_fetch,shamt,lw-misaligned,lh-misaligned,sw-misaligned,sh-misaligned}.S; do
  n=$(basename $(dirname $s))-$(basename $s .S)
  riscv64-unknown-elf-gcc -march=rv32im_zicsr_zifencei -mabi=ilp32 -static -mcmodel=medany -nostdlib -nostartfiles \
     -I$T/env/p -I$T/isa/macros/scalar -Ttests/link.ld $s -o tests/bin/$n.elf 2>tests/bin/$n.err || { echo "BUILD $n: $(head -1 tests/bin/$n.err)"; continue; }
  riscv64-unknown-elf-objcopy -O binary tests/bin/$n.elf tests/bin/$n.bin
  th=$(riscv64-unknown-elf-nm tests/bin/$n.elf | awk '$3=="tohost"{print $1}')
  ok=1
  for a in "-lat 2" "-lat 32" "-lat 5 -jitter 20 -seed 7"; do
    out=$(./obj/Vsoc -bin tests/bin/$n.bin -tohost $th -max 400000 -q $a 2>/dev/null) || { ok=0; [ "$n" = "$EXPECTED" ] || { echo "FAIL $n [$a]"; echo "$out" | head -4; }; break; }
  done
  if [ $ok = 1 ]; then pass=$((pass+1)); elif [ "$n" = "$EXPECTED" ]; then echo "$n: traps, as designed"; else fail=$((fail+1)); fi
done
echo "isa tests: $pass passed, $fail failed"
[ $fail = 0 ] && [ $pass -ge 60 ]

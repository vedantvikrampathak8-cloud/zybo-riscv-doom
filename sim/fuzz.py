#!/usr/bin/env python3
"""Random RV32IM programs. Every program runs in lockstep with the reference model under
random memory latency. Loads and stores hammer a few aliasing cache lines, loops and calls
hammer the branch predictor, a timer interrupt fires at random points, and misaligned and
illegal instructions take traps."""
import random, subprocess, sys, os
R = random.Random()
REG = [r for r in range(5, 32) if r not in (8, 9, 26, 27)]   # s0 data ptr, s1 loop, s10 io, s11 handler
ALU = "add sub sll slt sltu xor srl sra or and mul mulh mulhsu mulhu div divu rem remu".split()
ALI = "addi slti sltiu xori ori andi".split()
def r(): return "x%d" % R.choice(REG if R.random() < .5 else REG[:6])
def gen(n):
    o, lbl = [], [0]
    def new(): lbl[0] += 1; return "L%d" % lbl[0]
    def ins(depth):
        k = R.random()
        if k < .30: o.append(f"{R.choice(ALU)} {r()},{r()},{r()}")
        elif k < .42: o.append(f"{R.choice(ALI)} {r()},{r()},{R.randint(-2048,2047)}")
        elif k < .47: o.append(f"{R.choice(['slli','srli','srai'])} {r()},{r()},{R.randint(0,31)}")
        elif k < .50: o.append(f"li {r()},{R.choice([0,1,-1,0x80000000,0x7fffffff,R.getrandbits(32),R.getrandbits(8)])}")
        elif k < .76:
            # 3 regions 32 KB apart: same D$ index, different tag; few words so hazards are common
            sz = R.choice([1, 2, 4]); reg = R.choice([0, 0x8000, 0x10000]); off = R.randrange(0, 96 if R.random() < .7 else 2000, sz)
            t = r()
            base = "s0"
            if reg: o.append(f"li x3,{reg}"); o.append("add x3,x3,s0"); base = "x3"
            for _ in range(R.randint(1, 4)):
                off2 = min(2000, max(0, off + R.choice([0, 0, sz, -sz, 4 * R.randint(0, 3)]))) // sz * sz
                if R.random() < .02 and sz > 1: off2 += 1            # misaligned: must trap
                if R.random() < .5: o.append(f"{ {1:'sb',2:'sh',4:'sw'}[sz]} {r()},{off2}({base})")
                else: o.append(f"{ {1:R.choice(['lb','lbu']),2:R.choice(['lh','lhu']),4:'lw'}[sz]} {r()},{off2}({base})")
        elif k < .86:
            l = new(); o.append(f"{R.choice(['beq','bne','blt','bge','bltu','bgeu'])} {r()},{r()},{l}")
            for _ in range(R.randint(0, 5)): ins(depth + 1)
            o.append(l + ":")
        elif k < .89 and depth == 0:
            l = new(); o.append(f"li s1,{R.randint(2,12)}"); o.append(l + ":")
            for _ in range(R.randint(1, 8)): ins(depth + 1)
            o.append("addi s1,s1,-1"); o.append(f"bnez s1,{l}")
        elif k < .92: o.extend([f"call {b}{q}" for q in [R.randint(0,3)] for b in R.choice(["F", "G", "FG", "GF", "FGFG", "FFGG"])] if depth == 0 else ["nop"])
        elif k < .93: o.append(R.choice([".word 0xffffffff", "ecall", "ebreak", "csrw 0x7c0,x5"]))
        elif k < .95: o.append(R.choice([f"csrrw {r()},mscratch,{r()}", f"csrrs {r()},mscratch,{r()}", f"csrrci {r()},mscratch,{R.randint(0,31)}", f"csrr {r()},mcause", f"csrr {r()},mepc"]))
        elif k < .955: o.append("fence.i")
        elif k < .975:                                             # on-chip IO: led read-back, clock id
            o.append(f"sw {r()},12(s10)"); o.append(f"lw {r()},12(s10)"); o.append(f"lw {r()},32(s10)")
        elif k < .98:                                              # arm the timer
            o.append("lw x3,16(s10)"); o.append(f"addi x3,x3,{R.randint(0,4)}"); o.append("sw x3,24(s10)"); o.append("sw x0,28(s10)")
        else: o.append(f"auipc {r()},{R.getrandbits(20)}")
    while len(o) < n: ins(0)
    # F0-3 sit exactly 1 MB below G0-3, so their branches share BTB entries and tags
    fn = []
    for bank, sec in (("F", ".near"), ("G", ".far")):
        fn.append(f'.section {sec},"ax"')
        for f in range(4):
            fn.append(f".align 8\n{bank}{f}:"); body = len(o)
            for _ in range(R.randint(1, 6)): ins(9)
            for _ in range(R.randint(0, 6)):                       # dense short branches
                l = new(); o.append(f"{R.choice(['beq','bne','blt','bgeu'])} {r()},{r()},{l}"); o += ["addi x5,x5,1"] * R.randint(0, 2); o.append(l + ":")
            if R.random() < .3: o.append("j 9f"); o.append("nop"); o.append("9:")
            fn += o[body:]; del o[body:]; fn.append("ret")
    init = "\n".join(f"li x{q},{R.getrandbits(32)}" for q in REG)
    return f"""
.section .text.init
.globl _start
_start: la t0,handler; csrw mtvec,t0; la s0,buf; li s10,0x40200000; li s11,0
 li t0,0x80; csrw mie,t0; csrsi mstatus,8
 la x3,buf; li x4,0x18000
1: sw x4,0(x3); addi x3,x3,4; addi x4,x4,-4; bnez x4,1b
{init}
""" + "\n".join(o) + """
 fence.i
 la x3,buf; li x4,0x11000
2: lw x5,0(x3); addi x3,x3,4; addi x4,x4,-4; bnez x4,2b
 li x5,1; la x6,tohost; sw x5,0(x6)
3: j 3b
""" + "\n".join(fn) + """
.section .text,"ax"
.align 2
handler: csrr x4,mcause; bltz x4,1f
 csrr x4,mepc; addi x4,x4,4; csrw mepc,x4; mret
1: li x4,-1; sw x4,28(s10); mret
.section .tohost
.globl tohost
tohost: .word 0,0
.section .data
.align 12
buf: .space 0x18800
"""
def main():
    n = int(sys.argv[1]); seed0 = int(sys.argv[2]) if len(sys.argv) > 2 else 1; ins = traps = 0
    d = f"/tmp/fuzz{seed0}"; os.makedirs(d, exist_ok=True)
    for i in range(n):
        s = seed0 * 100000 + i; R.seed(s)
        open(d + "/a.S", "w").write(gen(R.randint(300, 3000)))
        subprocess.check_call(f"riscv64-unknown-elf-gcc -march=rv32im_zicsr_zifencei -mabi=ilp32 -nostdlib -Wl,--no-relax -Ttests/fuzz.ld {d}/a.S -o {d}/a.elf && riscv64-unknown-elf-objcopy -O binary {d}/a.elf {d}/a.bin", shell=True)
        th = subprocess.check_output(f"riscv64-unknown-elf-nm {d}/a.elf | awk '$3==\"tohost\"{{print $1}}'", shell=True, text=True).strip()
        a = R.choice(["-lat 1", "-lat 40", f"-lat 4 -jitter 25 -seed {s}", f"-lat 1 -jitter 3 -seed {s}"]).split()
        p = subprocess.run(["./obj/Vsoc", "-bin", d + "/a.bin", "-tohost", th, "-max", "8000000"] + a, capture_output=True, text=True)
        if p.returncode: print(f"FAIL seed {s} {a}\n" + p.stdout[:1500]); sys.exit(1)
        w = p.stdout.split("insns=")[1].split(); ins += int(w[0]); traps += int(p.stdout.split("traps=")[1].split()[0])
    print(f"{n} random programs ok, {ins} instructions compared, {traps} traps/interrupts")
main()

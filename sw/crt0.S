    .section .init.start, "ax"
    .globl _start
_start:
    .option push
    .option norelax
    la   gp, __global_pointer$
    .option pop
    la   sp, __stack_top
    la   t0, trap_entry
    csrw mtvec, t0
    csrw mie, zero
    la   a0, __data_start          # .data (skipped when it already runs in place)
    la   a1, __data_load
    la   a2, __data_end
    beq  a0, a1, 2f
1:  bgeu a0, a2, 2f
    lw   t0, 0(a1)
    sw   t0, 0(a0)
    addi a0, a0, 4
    addi a1, a1, 4
    j    1b
2:  la   a0, __bss_start
    la   a1, __bss_end
3:  bgeu a0, a1, 4f
    sw   zero, 0(a0)
    addi a0, a0, 4
    j    3b
4:  la   tp, __tls_start
    fence.i
    call main
5:  j    _start                    # quitting the game restarts it

# Trap entry: full frame, C handler may edit registers and mepc.
    .text
    .align 2
trap_entry:
    csrw mscratch, sp
    addi sp, sp, -144
    .irp r,1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    sw   x\r, 4*\r(sp)
    .endr
    csrr t0, mscratch
    sw   t0, 8(sp)
    csrr t0, mepc
    sw   t0, 128(sp)
    mv   a0, sp
    call trap_handler
    lw   t0, 128(sp)
    csrw mepc, t0
    .irp r,1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    lw   x\r, 4*\r(sp)
    .endr
    lw   sp, 8(sp)
    mret

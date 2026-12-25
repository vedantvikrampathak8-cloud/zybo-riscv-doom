// Register map of the SoC (rtl/soc.sv) and the PS UART it borrows.
#pragma once
#include <stdint.h>
#define REG(a)          (*(volatile uint32_t *)(a))

#define FB_PAGE(n)      ((uint8_t *)(0x40000000u + 0x10000u * (n)))  // 320x200x8, write only
#define PALETTE(i)      REG(0x40100000u + 4 * (i))                   // 0x00RRGGBB
#define VID_PAGE        REG(0x40200000u)    // w: page to show   r: bit1 busy, bit0 page
#define VID_FRAMES      REG(0x40200004u)
#define GPIO_IN         REG(0x40200008u)    // [7:4] switches, [3:0] buttons
#define GPIO_LED        REG(0x4020000Cu)
#define MTIME_LO        REG(0x40200010u)    // microseconds
#define MTIME_HI        REG(0x40200014u)
#define MTIMECMP_LO     REG(0x40200018u)
#define MTIMECMP_HI     REG(0x4020001Cu)
#define HW_CLK_HZ       REG(0x40200020u)

#define WAD_BASE        0x12000000u

#define UART            0xE0001000u         // PS UART1: the USB-UART on every Zybo
#define UART_CR         REG(UART + 0x00)
#define UART_MR         REG(UART + 0x04)
#define UART_BAUDGEN    REG(UART + 0x18)
#define UART_SR         REG(UART + 0x2C)
#define UART_FIFO       REG(UART + 0x30)
#define UART_BAUDDIV    REG(UART + 0x34)
#define UART_RXEMPTY    0x02u
#define UART_TXFULL     0x10u

// Doom on the Zybo RV32IM SoC: video, time, input, traps.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "doomgeneric.h"
#include "doomkeys.h"
#include "doomtype.h"
#include "d_event.h"
#include "m_controls.h"
#include "i_video.h"
#include "hw.h"
#include "platform.h"

// ---- video: copy into the hidden page, flip at vblank ------------------------
extern boolean palette_changed;
extern struct color colors[256];
static int      page = 1;                       // page being drawn
static uint32_t fps_t0, fps_n;

void __wrap_I_FinishUpdate(void)
{
    while (VID_PAGE & 2) {}                     // previous flip still pending
    uint32_t *d = (uint32_t *)FB_PAGE(page);
    const uint32_t *s = (const uint32_t *)I_VideoBuffer;
    for (int i = 0; i < 320 * 200 / 32; i++, d += 8, s += 8) {
        uint32_t a = s[0], b = s[1], c = s[2], e = s[3], f = s[4], g = s[5], h = s[6], k = s[7];
        d[0] = a; d[1] = b; d[2] = c; d[3] = e; d[4] = f; d[5] = g; d[6] = h; d[7] = k;
    }
    if (palette_changed) {
        for (int i = 0; i < 256; i++) PALETTE(i) = colors[i].r << 16 | colors[i].g << 8 | colors[i].b;
        palette_changed = false;
    }
    VID_PAGE = page;
    page ^= 1;

    fps_n++;                                    // SW3 up: print the frame rate
    uint32_t dt = MTIME_LO - fps_t0;
    if (dt >= 2000000) {
        if (GPIO_IN & 0x80) printf("%u.%u fps\n", (unsigned)(fps_n * 1000000ull / dt), (unsigned)(fps_n * 10000000ull / dt % 10));
        fps_t0 += dt; fps_n = 0;
    }
    GPIO_LED = fps_n >> 3;                      // slow heartbeat
}
void DG_DrawFrame(void) {}
void DG_SetWindowTitle(const char *t) { printf("%s\n", t); }

// ---- time --------------------------------------------------------------------
uint32_t DG_GetTicksMs(void)
{
    static uint32_t last, ms, rem;
    uint32_t now = MTIME_LO;
    rem += now - last; last = now;
    ms += rem / 1000; rem %= 1000;
    return ms;
}
void DG_SleepMs(uint32_t ms) { uint32_t t = MTIME_LO; while (MTIME_LO - t < ms * 1000) {} }

// ---- input -------------------------------------------------------------------
// Everything arrives over the USB-UART from tools/doom_keys.py, plus the board
// buttons. Control bytes are F0 and up, so a lost byte costs one event at most:
//   F1 key        key pressed          F0 key   key released
//   F2 b x y      mouse: button bits, movement + 64 (each 0..127)
//   F3            release everything (the PC window lost focus)
// Plain terminal characters also work. They have no release, so they are held briefly.
#define QN 128
static struct { uint8_t down, key; } q[QN];
static unsigned qh, qt;
static uint32_t hold[256];                      // release time of a tapped key, 0 = not tapped
static uint8_t  down[256];
static int      mx, my, mb, mb_seen, mb_last;   // mouse movement and buttons since last tic
static void ev(int d, int key)
{
    down[key] = d;
    if (qh - qt < QN) { q[qh % QN].down = d; q[qh % QN].key = key; qh++; }
}
static void tap(int key, uint32_t now) { if (!hold[key]) ev(1, key); hold[key] = (now + 140) | 1; }

// A 2 ms timer interrupt empties the 64-byte UART FIFO, so nothing is lost while a
// level loads. The ring has one writer (interrupt) and one reader (game).
#define RXN 2048
static volatile uint8_t  rx[RXN];
static volatile unsigned rxh, rxt;
static void rx_timer(void)
{
    while (!(UART_SR & UART_RXEMPTY)) {
        uint8_t c = UART_FIFO;
        if (rxh - rxt < RXN) { rx[rxh % RXN] = c; rxh++; }
    }
    uint32_t hi, lo;
    do { hi = MTIME_HI; lo = MTIME_LO; } while (hi != MTIME_HI);
    uint64_t t = ((uint64_t)hi << 32 | lo) + 2000;
    MTIMECMP_HI = ~0u; MTIMECMP_LO = (uint32_t)t; MTIMECMP_HI = t >> 32;
}
static void rx_start(void)
{
    rx_timer();
    __asm__ volatile("csrs mie, %0; csrsi mstatus, 8" :: "r"(0x80));
}

static void poll_uart(uint32_t now)
{
    enum { IDLE, ESC, CSI, DOWN, UP, MB, MX, MY };
    static int st, b, x; static uint32_t esc_t;
    while (rxt != rxh) {
        int c = rx[rxt % RXN];
        rxt++;
        if ((st == DOWN || st == UP) && (c < 0xF0 || c == 0xFF)) { ev(st == DOWN, c); st = IDLE; continue; }
        if (c >= 0xF0) {
            st = c == 0xF1 ? DOWN : c == 0xF0 ? UP : c == 0xF2 ? MB : IDLE;
            if (c == 0xF3) { for (int i = 0; i < 256; i++) if (down[i]) ev(0, i); mb = 0; }
            continue;
        }
        if (st == MB) { b = c; st = MX; continue; }
        if (st == MX) { x = c; st = MY; continue; }
        if (st == MY) { mx += x - 64; my += c - 64; mb = b; mb_seen |= b; st = IDLE; continue; }
        if (st == CSI) {                        // ESC [ x : terminal arrow keys
            st = IDLE;
            if (c == 'A') tap(KEY_UPARROW, now); else if (c == 'B') tap(KEY_DOWNARROW, now);
            else if (c == 'C') tap(KEY_RIGHTARROW, now); else if (c == 'D') tap(KEY_LEFTARROW, now);
            continue;
        }
        if (st == ESC && c == '[') { st = CSI; continue; }
        if (st == ESC) { tap(KEY_ESCAPE, now); st = IDLE; }
        if (c == 27) { st = ESC; esc_t = now; continue; }
        if (c == '\n') c = KEY_ENTER;
        if (c == 8) c = KEY_BACKSPACE;
        if (c == ' ') tap(KEY_USE, now);
        if (c == 'f') tap(KEY_FIRE, now);
        if (c == ',') tap(KEY_STRAFE_L, now);
        if (c == '.') tap(KEY_STRAFE_R, now);
        tap(c, now);
    }
    if (st == ESC && now - esc_t > 30) { tap(KEY_ESCAPE, now); st = IDLE; }
}
// Called once per game tic. A click shorter than a tic is still reported once.
void __real_I_GetEvent(void);
void __wrap_I_GetEvent(void)
{
    __real_I_GetEvent();
    int b = mb | mb_seen;
    if (mx || my || b != mb_last) {
        event_t e = { ev_mouse, b, mx, my };
        D_PostEvent(&e);
        mb_last = b; mx = my = 0;
    }
    mb_seen = 0;
}
static void poll_buttons(void)
{
    // SW0 down: BTN3 left, BTN2 forward, BTN1 right, BTN0 fire
    // SW0 up  : BTN3 escape, BTN2 back, BTN1 use, BTN0 enter      SW1 up: run
    static const uint8_t map[2][4] = {
        { KEY_FIRE, KEY_RIGHTARROW, KEY_UPARROW, KEY_LEFTARROW },
        { KEY_ENTER, KEY_USE, KEY_DOWNARROW, KEY_ESCAPE } };
    static uint8_t cur[5];
    uint32_t g = GPIO_IN;
    for (int i = 0; i < 5; i++) {
        uint8_t k = i == 4 ? ((g & 0x20) ? KEY_RSHIFT : 0) : (g >> i & 1) ? map[g >> 4 & 1][i] : 0;
        if (k != cur[i]) {
            if (cur[i]) ev(0, cur[i]);
            if (k) ev(1, k);
            cur[i] = k;
        }
    }
}
int DG_GetKey(int *pressed, unsigned char *key)
{
    if (qh == qt) {
        uint32_t now = DG_GetTicksMs();
        static uint32_t last = ~0u;
        if (now == last) return 0;              // one poll per millisecond is plenty
        last = now;
        poll_buttons();
        poll_uart(now);
        for (int i = 0; i < 256; i++) if (hold[i] && (int32_t)(now - hold[i]) > 0) { hold[i] = 0; ev(0, i); }
        if (qh == qt) return 0;
    }
    *pressed = q[qt % QN].down; *key = q[qt % QN].key; qt++;
    return 1;
}

// ---- traps: timer, misaligned accesses; everything else is reported -------------
void trap_handler(uint32_t *x)                  // x[0..31] registers, x[32] pc
{
    uint32_t cause, tval;
    __asm__ volatile("csrr %0, mcause" : "=r"(cause));
    __asm__ volatile("csrr %0, mtval" : "=r"(tval));
    if (cause == 0x80000007) { rx_timer(); return; }
    if (cause == 4 || cause == 6) {
        uint32_t ir = *(uint32_t *)x[32], f3 = ir >> 12 & 7, n = 1u << (f3 & 3), v = 0;
        uint8_t *p = (uint8_t *)tval;
        if (cause == 4) {
            for (uint32_t i = 0; i < n; i++) v |= (uint32_t)p[i] << 8 * i;
            if (f3 == 1) v = (int32_t)(int16_t)v;
            uint32_t rd = ir >> 7 & 31;
            if (rd) x[rd] = v;
        } else {
            v = (ir >> 20 & 31) ? x[ir >> 20 & 31] : 0;
            for (uint32_t i = 0; i < n; i++) p[i] = v >> 8 * i;
        }
        x[32] += 4;
        return;
    }
    printf("\n*** trap: cause %u, pc %08x, tval %08x, ra %08x, sp %08x\n", (unsigned)cause,
           (unsigned)x[32], (unsigned)tval, (unsigned)x[1], (unsigned)x[2]);
    GPIO_LED = 0xF;
    for (;;) {}
}

// ---- start ---------------------------------------------------------------------
unsigned int wad_size;

static const char *wad_name(void)               // name the game expects, from the contents
{
    const int *h = (const int *)WAD_BASE;
    int map01 = 0, e2 = 0, e4 = 0;
    for (int i = 0; i < h[1]; i++) {
        const char *n = (const char *)WAD_BASE + h[2] + 16 * i + 8;
        if (!strncmp(n, "MAP01", 8)) map01 = 1;
        if (!strncmp(n, "E2M1", 8)) e2 = 1;
        if (!strncmp(n, "E4M1", 8)) e4 = 1;
    }
    (void)e4;                                   // d_main.c tells registered from Ultimate itself
    return map01 ? "doom2.wad" : e2 ? "doom.wad" : "doom1.wad";
}

int main(void)
{
    uart_init();
    printf("\nZybo RV32IM SoC, %u MHz\n", (unsigned)(HW_CLK_HZ / 1000000));
    for (int p = 0; p < 2; p++) memset(FB_PAGE(p), 0, 64000);
    const uint32_t *h = (const uint32_t *)WAD_BASE;
    if (memcmp(h, "IWAD", 4)) {
        printf("no IWAD at %08x: load the WAD before starting the CPU\n", WAD_BASE);
        for (;;) {}
    }
    wad_size = h[2] + 16 * h[1];
    const char *name = wad_name();
    fs_add_rom(name, (const void *)WAD_BASE, wad_size);
    fps_t0 = MTIME_LO;
    mousebfire = 0; mousebuse = 1; mousebforward = 2;       // left, right, middle
    mousebprevweapon = 3; mousebnextweapon = 4;             // wheel
    mousebstrafe = -1;
    rx_start();

    static char *argv[] = { "doom", "-iwad", NULL,
#ifdef DOOM_ARGS
        DOOM_ARGS,
#endif
        NULL };
    int argc = 0;
    argv[2] = (char *)name;
    while (argv[argc]) argc++;
    doomgeneric_Create(argc, argv);
    for (;;) doomgeneric_Tick();
}
void DG_Init(void) {}

void __real_I_Quit(void);
void __wrap_I_Quit(void) { __real_I_Quit(); exit(0); }

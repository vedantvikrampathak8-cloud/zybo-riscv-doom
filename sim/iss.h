// Small RV32IM reference model, written independently of the RTL. It has its own
// memory, so a cache bug in the DUT shows up as a wrong load value.
#pragma once
#include <cstdint>
#include <cstring>
#include <vector>

struct Iss {
    static constexpr uint32_t BASE = 0x10000000;
    std::vector<uint8_t> mem;
    uint32_t x[32] = {}, pc = BASE;
    uint32_t mstatus = 0x1800, mie = 0, mtvec = BASE, mscratch = 0, mepc = 0, mcause = 0, mtval = 0;
    // result of the last step
    bool trapped = false, wrote = false, volatile_rd = false;
    uint32_t rd = 0, st_addr = 0, st_data = 0; bool stored = false;

    explicit Iss(size_t bytes) : mem(bytes) {}
    bool in_mem(uint32_t a) const { return a >= BASE && a - BASE + 4 <= mem.size(); }

    void take_trap(uint32_t cause, uint32_t tval) {
        mepc = pc; mcause = cause; mtval = tval;
        mstatus = (mstatus & ~0x88u) | ((mstatus & 8) ? 0x80 : 0);
        pc = mtvec; trapped = true;
    }
    bool csr(uint32_t a, uint32_t *&p, bool &vol) {
        static uint32_t scratch; scratch = 0; vol = false; p = &scratch;
        switch (a) {
            case 0x300: p = &mstatus; return true;
            case 0x304: p = &mie; return true;
            case 0x305: p = &mtvec; return true;
            case 0x340: p = &mscratch; return true;
            case 0x341: p = &mepc; return true;
            case 0x342: p = &mcause; return true;
            case 0x343: p = &mtval; return true;
            case 0x301: scratch = 0x40001100; return true;
            case 0x310: case 0xF11: case 0xF12: case 0xF13: case 0xF14: return true;
            case 0x344: case 0xB00: case 0xB02: case 0xB80: case 0xB82: case 0xC00: case 0xC01:
            case 0xC02: case 0xC80: case 0xC81: case 0xC82: vol = true; return true;
        }
        return false;
    }
    void step() {
        trapped = wrote = stored = volatile_rd = false; rd = 0;
        uint32_t ir; if (!in_mem(pc)) { take_trap(1, pc); return; }
        memcpy(&ir, &mem[pc - BASE], 4);
        uint32_t op = ir & 0x7f, f3 = ir >> 12 & 7, f7 = ir >> 25;
        uint32_t d = ir >> 7 & 31, s1 = ir >> 15 & 31, s2 = ir >> 20 & 31;
        uint32_t a = x[s1], b = x[s2], npc = pc + 4, r = 0; bool we = false;
        int32_t ii = (int32_t)ir >> 20;
        int32_t is = ((int32_t)(ir & 0xfe000000) >> 20) | d;
        int32_t ib = ((int32_t)(ir & 0x80000000) >> 19) | ((ir & 0x80) << 4) | (ir >> 20 & 0x7e0) | (ir >> 7 & 0x1e);
        int32_t ij = ((int32_t)(ir & 0x80000000) >> 11) | (ir & 0xff000) | (ir >> 9 & 0x800) | (ir >> 20 & 0x7fe);
        switch (op) {
        case 0x37: r = ir & 0xfffff000; we = true; break;
        case 0x17: r = pc + (ir & 0xfffff000); we = true; break;
        case 0x6f: r = npc; npc = pc + ij; we = true; if (npc & 2) { take_trap(0, npc); return; } break;
        case 0x67: if (f3) goto ill; r = npc; npc = (a + ii) & ~1u; we = true;
                   if (npc & 2) { take_trap(0, npc); return; } break;
        case 0x63: { bool t;
            switch (f3) { case 0: t = a == b; break; case 1: t = a != b; break;
                case 4: t = (int32_t)a < (int32_t)b; break; case 5: t = (int32_t)a >= (int32_t)b; break;
                case 6: t = a < b; break; case 7: t = a >= b; break; default: goto ill; }
            if (t) { npc = pc + ib; if (npc & 2) { take_trap(0, npc); return; } } break; }
        case 0x03: { uint32_t ad = a + ii; if (f3 == 3 || f3 > 5) goto ill;
            if (((f3 & 3) == 1 && (ad & 1)) || ((f3 & 3) == 2 && (ad & 3))) { take_trap(4, ad); return; }
            we = true;
            if (in_mem(ad & ~3u)) { uint32_t w; memcpy(&w, &mem[(ad & ~3u) - BASE], 4); w >>= 8 * (ad & 3);
                r = f3 == 0 ? (int32_t)(int8_t)w : f3 == 1 ? (int32_t)(int16_t)w : f3 == 2 ? w : f3 == 4 ? (w & 0xff) : (w & 0xffff);
            } else volatile_rd = true; break; }
        case 0x23: { uint32_t ad = a + is; if (f3 > 2) goto ill;
            if ((f3 == 1 && (ad & 1)) || (f3 == 2 && (ad & 3))) { take_trap(6, ad); return; }
            stored = true; st_addr = ad; st_data = b;
            if (in_mem(ad & ~3u)) memcpy(&mem[ad - BASE], &b, 1u << f3); break; }
        case 0x13: we = true;
            switch (f3) { case 0: r = a + ii; break; case 2: r = (int32_t)a < ii; break; case 3: r = a < (uint32_t)ii; break;
                case 4: r = a ^ ii; break; case 6: r = a | ii; break; case 7: r = a & ii; break;
                case 1: if (f7) goto ill; r = a << s2; break;
                case 5: if (f7 == 0) r = a >> s2; else if (f7 == 0x20) r = (int32_t)a >> s2; else goto ill; } break;
        case 0x33: we = true;
            if (f7 == 1) { int64_t sa = (int32_t)a, sb = (int32_t)b;
                switch (f3) { case 0: r = a * b; break; case 1: r = (uint64_t)(sa * sb) >> 32; break;
                    case 2: r = (uint64_t)(sa * (int64_t)(uint64_t)b) >> 32; break; case 3: r = ((uint64_t)a * b) >> 32; break;
                    case 4: r = b == 0 ? ~0u : (a == 0x80000000 && b == ~0u) ? a : (int32_t)a / (int32_t)b; break;
                    case 5: r = b == 0 ? ~0u : a / b; break;
                    case 6: r = b == 0 ? a : (a == 0x80000000 && b == ~0u) ? 0 : (int32_t)a % (int32_t)b; break;
                    case 7: r = b == 0 ? a : a % b; break; }
            } else if (f7 == 0) switch (f3) { case 0: r = a + b; break; case 1: r = a << (b & 31); break;
                    case 2: r = (int32_t)a < (int32_t)b; break; case 3: r = a < b; break; case 4: r = a ^ b; break;
                    case 5: r = a >> (b & 31); break; case 6: r = a | b; break; case 7: r = a & b; break; }
            else if (f7 == 0x20 && f3 == 0) r = a - b;
            else if (f7 == 0x20 && f3 == 5) r = (int32_t)a >> (b & 31);
            else goto ill; break;
        case 0x0f: if (f3 > 1) goto ill; break;
        case 0x73:
            if (ir == 0x73) { take_trap(11, 0); return; }
            if (ir == 0x100073) { take_trap(3, pc); return; }
            if (ir == 0x10500073) break;
            if (ir == 0x30200073) { npc = mepc; mstatus = (mstatus & ~8u) | ((mstatus >> 4) & 8) | 0x80; break; }
            if ((f3 & 3) == 0) goto ill;
            { uint32_t *p; bool vol; uint32_t ca = ir >> 20; bool wr = (f3 & 3) == 1 || s1 != 0;
              if (!csr(ca, p, vol) || (wr && (ca >> 10) == 3)) goto ill;
              r = *p; volatile_rd = vol; we = true;
              uint32_t src = (f3 & 4) ? s1 : a;
              if (wr) { uint32_t v = (f3 & 3) == 1 ? src : (f3 & 3) == 2 ? (r | src) : (r & ~src);
                  switch (ca) { case 0x300: v = (v & 0x88) | 0x1800; break; case 0x304: v &= 0x880; break;
                      case 0x305: case 0x341: v &= ~3u; break; case 0x301: v = *p; break; }
                  *p = v; } } break;
        default: ill: take_trap(2, ir); return;
        }
        if (we && d) { x[d] = r; wrote = true; rd = d; }
        pc = npc;
    }
};

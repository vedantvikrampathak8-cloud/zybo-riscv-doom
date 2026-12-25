// Verilator testbench: DDR and PS-UART models, lockstep checker, video capture.
#include "Vsoc.h"
#include "Vsoc___024root.h"
#include "verilated.h"
#include "iss.h"
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <string>
#include <random>

static std::mt19937 rng(1);
static uint32_t rnd(uint32_t n) { return n ? rng() % n : 0; }

static const uint32_t BASE = Iss::BASE;
static std::vector<uint8_t> ddr(64u << 20);

static void load(const char *fn, uint32_t addr, std::vector<uint8_t> &m) {
    FILE *f = fopen(fn, "rb"); if (!f) { perror(fn); exit(2); }
    size_t n = fread(&m[addr - BASE], 1, m.size() - (addr - BASE), f); fclose(f);
    fprintf(stderr, "[tb] %s: %zu bytes at %08x\n", fn, n, addr);
}

struct Opt { int lat = 32, jitter = 0; bool lockstep = true, quiet = false, fps = false; uint64_t max = ~0ull;
    uint32_t tohost = 0; std::string frames; int every = 1; std::string keys; std::string until; } o;

int main(int argc, char **argv) {
    std::string bin, wad;
    for (int i = 1; i < argc; i++) { std::string a = argv[i]; auto nx = [&] { return argv[++i]; };
        if (a == "-bin") bin = nx(); else if (a == "-wad") wad = nx(); else if (a == "-lat") o.lat = atoi(nx());
        else if (a == "-jitter") o.jitter = atoi(nx()); else if (a == "-seed") rng.seed(atoi(nx()));
        else if (a == "-nolock") o.lockstep = false; else if (a == "-max") o.max = strtoull(nx(), 0, 0);
        else if (a == "-tohost") o.tohost = strtoul(nx(), 0, 16); else if (a == "-frames") o.frames = nx();
        else if (a == "-every") o.every = atoi(nx()); else if (a == "-q") o.quiet = true; else if (a == "-fps") o.fps = true;
        else if (a == "-keys") o.keys = nx(); else if (a == "-until") o.until = nx();
        else { fprintf(stderr, "bad arg %s\n", a.c_str()); return 2; } }
    load(bin.c_str(), BASE, ddr);
    if (!wad.empty()) load(wad.c_str(), 0x12000000, ddr);
    Iss iss(o.lockstep ? ddr.size() : 4);
    if (o.lockstep) iss.mem = ddr;

    // key script: "ms:hexbytes,ms:hexbytes"
    std::deque<std::pair<uint64_t, uint8_t>> keys;
    for (size_t p = 0; p < o.keys.size();) { char *e; uint64_t ms = strtoull(&o.keys[p], &e, 10); p = e - &o.keys[0] + 1;
        while (p + 1 < o.keys.size() + 1 && isxdigit(o.keys[p])) { keys.push_back({ms * 100000, (uint8_t)strtoul(o.keys.substr(p, 2).c_str(), 0, 16)}); p += 2; }
        p++; }

    auto *d = new Vsoc; auto *r = d->rootp;
    d->rst = d->prst = 1; d->btn = d->sw = 0;

    struct Rd { uint32_t a; int len; uint64_t rdy; };
    std::deque<Rd> iq, dq; int ib = 0, db = 0; bool iv = false, dv = false;
    std::deque<std::pair<uint32_t, int>> awq; std::deque<std::pair<uint64_t, uint8_t>> wq; struct Wr { uint32_t a; int n; uint64_t d[16], t; }; std::deque<Wr> bq;
    uint64_t rbytes = 0, wbytes = 0, insns = 0, flips = 0, vframes = 0, traps = 0;
    bool gpr = false, gpw_aw = false, gpw_w = false; uint32_t gpa = 0, gpd = 0; uint64_t gpt = 0;
    std::string line; int rc = -1; uint32_t last_pc[16] = {}; int lp = 0;
    std::vector<uint8_t> img(640 * 480 * 3); int vx = 0, vy = 0; bool ode = false, ovs = true, opage = false;
    uint64_t t = 0; uint64_t last_ret = 0;

    for (; t < o.max && rc < 0; t++) {
        if (t == 20) { d->rst = 0; d->prst = 0; }
        // ---- combinational inputs for this cycle, driven while clk is low
        d->i_arready = iq.empty() && !(o.jitter && rnd(3) == 0);
        d->d_arready = dq.empty() && !(o.jitter && rnd(3) == 0);
        auto rch = [&](std::deque<Rd> &q, int beat, bool &v) { if (!v) v = !q.empty() && t >= q.front().rdy && !(o.jitter && rnd(4) == 0); return v; };
        d->i_rvalid = rch(iq, ib, iv); d->d_rvalid = rch(dq, db, dv);
        d->i_rdata = d->d_rdata = 0xDEADBEEFDEADBEEFull; d->i_rlast = d->d_rlast = 0;
        if (iv) { memcpy(&d->i_rdata, &ddr[(iq.front().a - BASE + 8 * ib) & (ddr.size() - 1)], 8); d->i_rlast = ib == iq.front().len; }
        if (dv) { memcpy(&d->d_rdata, &ddr[(dq.front().a - BASE + 8 * db) & (ddr.size() - 1)], 8); d->d_rlast = db == dq.front().len; }
        d->d_awready = awq.size() < 2 && !(o.jitter && rnd(3) == 0);
        d->d_wready = wq.size() < 16 && !(o.jitter && rnd(3) == 0);
        d->d_bvalid = !bq.empty() && t >= bq.front().t;
        // memory changes only when the response is given: earlier reads must see the old data
        if (d->d_bvalid) for (int i = 0; i < bq.front().n; i++) memcpy(&ddr[(bq.front().a - BASE + 8 * i) & (ddr.size() - 1)], &bq.front().d[i], 8);
        d->p_arready = d->p_awready = d->p_wready = 1;
        d->p_rvalid = gpr && t >= gpt; d->p_rdata = gpd; d->p_bvalid = gpw_aw && gpw_w && t >= gpt;
        d->clk = 0; if ((t & 3) == 2) d->pclk = 0; d->eval();

        // ---- sample handshakes just before the edge
        if (d->i_arvalid && d->i_arready) { iq.push_back({d->i_araddr, d->i_arlen, t + o.lat + rnd(o.jitter)}); rbytes += 8 * (d->i_arlen + 1); }
        if (d->d_arvalid && d->d_arready) { dq.push_back({d->d_araddr, d->d_arlen, t + o.lat + rnd(o.jitter)}); rbytes += 8 * (d->d_arlen + 1); }
        if (iv && d->i_rready) { iv = false; if (ib++ == iq.front().len) { ib = 0; iq.pop_front(); } }
        if (dv && d->d_rready) { dv = false; if (db++ == dq.front().len) { db = 0; dq.pop_front(); } }
        if (d->d_awvalid && d->d_awready) awq.push_back({d->d_awaddr, d->d_awlen});
        if (d->d_wvalid && d->d_wready) wq.push_back({d->d_wdata, d->d_wlast});
        if (d->d_bvalid && d->d_bready) bq.pop_front();
        if (!awq.empty() && (int)wq.size() > awq.front().second) {      // whole burst present: commit
            int n = awq.front().second + 1; Wr w{awq.front().first, n, {}, 0};
            for (int i = 0; i < n; i++) { w.d[i] = wq.front().first;
                if (wq.front().second != (i == n - 1)) { fprintf(stderr, "[tb] WLAST wrong\n"); rc = 1; } wq.pop_front(); }
            awq.pop_front(); w.t = t + 12 + rnd(4 * o.jitter); bq.push_back(w); wbytes += 8 * n;
        }
        // PS UART1
        if (d->p_rvalid) gpr = false;
        if (d->p_bvalid) gpw_aw = gpw_w = false;
        if (d->p_arvalid) { gpr = true; gpt = t + 25; gpa = d->p_addr;
            gpd = 0; bool rx = !keys.empty() && t >= keys.front().first;
            if (gpa == 0xE000102C) gpd = 0x8 | (rx ? 0 : 2);
            if (gpa == 0xE0001030 && rx) { gpd = keys.front().second; keys.pop_front(); } }
        if (d->p_awvalid) { gpw_aw = true; gpa = d->p_addr; gpt = t + 25; }
        if (d->p_wvalid) { gpw_w = true;
            if (d->p_addr == 0xE0001030) { char c = d->p_wdata; if (!o.quiet) { putchar(c); if (c == '\n') fflush(stdout); }
                if (c == '\n') { if (!o.until.empty() && line.find(o.until) != std::string::npos) rc = 0; line.clear(); } else line += c; } }

        d->clk = 1; bool pe = (t & 3) == 0; if (pe) d->pclk = 1; d->eval();

        // ---- lockstep
        if (d->tr_trap && o.lockstep) {
            traps++;
            uint32_t pc0 = iss.pc;
            bool is_irq = r->soc__DOT__u_core__DOT__mcause >> 31;
            if (is_irq) { iss.take_trap(0x80000007, 0); }
            else { iss.step(); if (!iss.trapped) { printf("[lockstep] DUT trapped at %08x, model did not\n", pc0); rc = 1; } }
            if (rc < 0 && (iss.mepc != r->soc__DOT__u_core__DOT__mepc || iss.mcause != r->soc__DOT__u_core__DOT__mcause || iss.mtval != r->soc__DOT__u_core__DOT__mtval)) {
                printf("[lockstep] trap CSRs differ: model epc %08x cause %08x tval %08x, DUT %08x %08x %08x\n", iss.mepc, iss.mcause, iss.mtval,
                       r->soc__DOT__u_core__DOT__mepc, r->soc__DOT__u_core__DOT__mcause, r->soc__DOT__u_core__DOT__mtval); rc = 1; }
        }
        if (d->tr_valid) {
            insns++; last_ret = t; last_pc[lp++ & 15] = d->tr_pc;
            if (o.lockstep) {
                uint32_t epc = iss.pc; iss.step();
                if (iss.volatile_rd && iss.wrote) iss.x[iss.rd] = d->tr_data;
                bool bad = iss.trapped || epc != d->tr_pc || iss.wrote != (bool)d->tr_we ||
                           (iss.wrote && (iss.rd != d->tr_rd || iss.x[iss.rd] != d->tr_data));
                if (bad) { printf("[lockstep] mismatch at cycle %llu insn %llu: DUT pc %08x we %d x%d=%08x | model pc %08x we %d x%d=%08x trap %d\n",
                        (unsigned long long)t, (unsigned long long)insns, d->tr_pc, d->tr_we, d->tr_rd, d->tr_data, epc, iss.wrote, iss.rd, iss.x[iss.rd], iss.trapped); rc = 1; }
                if (o.tohost && iss.stored && iss.st_addr == o.tohost && iss.st_data) { rc = iss.st_data == 1 ? 0 : 1; if (rc) printf("FAIL test %u\n", iss.st_data >> 1); }
            }
        }
        if (t - last_ret > 200000 && t > 5000) { printf("[tb] hang: nothing retired since cycle %llu, last pc %08x\n", (unsigned long long)last_ret, last_pc[(lp - 1) & 15]); rc = 1; }

        // ---- what a monitor would see
        if (pe && !o.frames.empty()) {
            if (d->vid_de) { if (vx < 640 && vy < 480) { uint8_t *p = &img[3 * (vy * 640 + vx)]; p[0] = d->vid_r; p[1] = d->vid_g; p[2] = d->vid_b; } vx++; }
            if (ode && !d->vid_de) { if (vx != 640) { printf("[tb] line %d has %d pixels\n", vy, vx); rc = 1; } vx = 0; vy++; }
            if (ovs && !d->vid_vs) { if (vframes > 1 && vy != 480) { printf("[tb] frame has %d lines\n", vy); rc = 1; }
                if (vframes % o.every == 0) { char fn[512]; snprintf(fn, sizeof fn, "%s%05llu.ppm", o.frames.c_str(), (unsigned long long)vframes);
                    FILE *f = fopen(fn, "wb"); fprintf(f, "P6\n640 480\n255\n"); fwrite(img.data(), 1, img.size(), f); fclose(f); }
                vframes++; vy = 0; }
            ode = d->vid_de; ovs = d->vid_vs;
        }
        if (o.fps && t % 100000000 == 0 && t) {            // one simulated second at 100 MHz
            static uint64_t f0 = 0, i0 = 0;
            printf("[tb] second %llu: %llu frames, %.1f MIPS\n", (unsigned long long)(t / 100000000), (unsigned long long)(flips - f0), (insns - i0) / 1e6);
            fflush(stdout); f0 = flips; i0 = insns; }
        bool pq = r->soc__DOT__page_req; if (pq != opage) { flips++; opage = pq; }
    }
    if (rc == 1) { printf("last pcs:"); for (int i = 0; i < 16; i++) printf(" %08x", last_pc[(lp + i) & 15]); printf("\n"); }
    if (!o.quiet || rc != 0) {
#define S(n) (unsigned long long)r->soc__DOT__u_core__DOT__##n
        printf("[tb] rc=%d cycles=%llu insns=%llu CPI=%.3f traps=%llu flips=%llu read=%lluKB written=%lluKB lockstep=%d\n", rc, (unsigned long long)t,
               (unsigned long long)insns, (double)t / (insns ? insns : 1), (unsigned long long)traps, (unsigned long long)flips, (unsigned long long)rbytes >> 10, (unsigned long long)wbytes >> 10, o.lockstep);
        double c = t / 100.0;
        printf("[tb] %% of cycles: dcache %.1f  load-use %.1f  muldiv %.1f  io %.1f  fetch-empty %.1f | I$ misses %llu, D$ misses %llu, branches %llu, mispredicted %llu (jalr %llu)\n",
               S(st_dcstall) / c, S(st_loaduse) / c, S(st_muldiv) / c, S(st_io) / c, S(st_empty) / c, S(st_icmiss), S(st_dcmiss), S(st_br), S(st_misp), S(st_ret));
    }
    return rc < 0 ? 3 : rc;
}

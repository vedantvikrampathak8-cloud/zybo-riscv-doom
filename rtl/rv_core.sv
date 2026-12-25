// RV32IM_Zicsr_Zifencei machine-mode core, single issue, in order.
//
//   F  : I$ and BTB outputs for pc_f, push into a 4-entry fetch queue
//   D  : decode, register read, hazard check, branch target adder
//   X  : forwarding, ALU, branch resolve, data address -> D$
//   M  : D$ hit / load align, mul, div, CSR, traps, uncached IO
//   W  : register write
//
// Address map as seen by the core
//   0x0000_0000 - 0x3FFF_FFFF  cached, AXI to PS DDR
//   0x4000_0000 - 0x7FFF_FFFF  on-chip IO. Stores are posted (1 cycle)
//   0x8000_0000 - 0xFFFF_FFFF  PS peripherals through S_AXI_GP. Fully ordered
`default_nettype none

module rv_core #(
    parameter [31:0] RESET_PC = 32'h1000_0000,
    parameter int    BTB_LOG2 = 9
) (
    input  wire         clk,
    input  wire         rst,

    // I$
    output logic [31:0] ic_pc_next,
    output logic [31:0] ic_pc_f,
    input  wire         ic_hit,
    input  wire  [31:0] ic_data,
    output logic        ic_miss_req,
    output logic [31:0] ic_miss_addr,
    input  wire         ic_miss_done,
    input  wire         ic_ready,
    output logic        ic_inval_req,
    input  wire         ic_inval_ack,

    // D$
    output logic [31:0] dc_x_addr,
    output logic        dc_adv,
    output logic [31:0] dc_m_addr,
    output logic        dc_m_load,
    output logic        dc_m_store,
    output logic [3:0]  dc_m_be,
    output logic [31:0] dc_m_wdata,
    input  wire         dc_m_stall,
    input  wire  [31:0] dc_m_rdata,
    output logic        dc_alt_sel,
    output logic [31:0] dc_alt_data,
    output logic        dc_flush_req,
    input  wire         dc_flush_done,

    // uncached IO: 1-cycle request pulse, ack for everything but on-chip stores
    output logic        io_valid,
    output logic        io_we,
    output logic [31:0] io_addr,
    output logic [31:0] io_wdata,
    output logic [3:0]  io_be,
    input  wire         io_ack,
    input  wire  [31:0] io_rdata,

    input  wire         irq_timer,
    input  wire         irq_ext,
    input  wire  [63:0] mtime,

    // retirement trace, used by the testbench only
    output logic        tr_valid,
    output logic [31:0] tr_pc,
    output logic        tr_we,
    output logic [4:0]  tr_rd,
    output logic [31:0] tr_data,
    output logic        tr_trap
);
    // ALU operations
    localparam [2:0] ALU_ADD = 3'd0, ALU_SLL = 3'd1, ALU_SLT = 3'd2, ALU_SLTU = 3'd3,
                     ALU_XOR = 3'd4, ALU_SR  = 3'd5, ALU_OR  = 3'd6, ALU_AND  = 3'd7;

    // =====================================================================
    // Global control
    // =====================================================================
    logic        stall_m;                   // freezes X, M, W and D pop
    wire         adv = ~stall_m;
    logic        redir_q;                   // registered redirect, flushes F/D/X
    logic [31:0] redir_pc;
    logic        m_redirect;                // trap / mret / serialising op in M
    logic [31:0] m_redirect_pc;

    // =====================================================================
    // F : next-pc, BTB, fetch queue
    // =====================================================================
    logic [31:0] pc_f, pc_next;
    logic        f_valid;
    logic        miss_q;
    logic [31:0] miss_pc;
    logic [2:0]  fq_cnt;

    // BTB entry: valid, tag, target[31:2], 2-bit counter
    localparam int BTAG_W = 9;
    localparam int BTB_W  = 1 + BTAG_W + 30 + 2;
    logic [BTB_W-1:0] btb_q;
    logic             btb_we;
    logic [BTB_LOG2-1:0] btb_wa;
    logic [BTB_W-1:0]    btb_wd;
    ram_sdp #(.W(BTB_W), .AW(BTB_LOG2)) u_btb (
        .clk, .we(btb_we), .waddr(btb_wa), .wdata(btb_wd),
        .re(1'b1), .raddr(pc_next[BTB_LOG2+1:2]), .rdata(btb_q));

    wire        f_btb_hit = btb_q[BTB_W-1] &
                            (btb_q[32 +: BTAG_W] == pc_f[BTB_LOG2+2 +: BTAG_W]);
    wire [1:0]  f_ctr     = btb_q[1:0];
    wire        f_pt      = f_btb_hit & f_ctr[1];
    wire [31:0] f_ptgt    = {btb_q[31:2], 2'b00};

    wire f_ok   = f_valid & ~miss_q & ~redir_q;
    wire f_push = f_ok & ic_hit;
    wire f_miss = f_ok & ~ic_hit;
    wire can_fetch = (redir_q | (fq_cnt <= 3'd2)) & ~miss_q & ic_ready;

    always_comb begin
        if (redir_q)              pc_next = redir_pc;
        else if (f_valid & f_pt)  pc_next = f_ptgt;
        else if (f_valid)         pc_next = pc_f + 32'd4;
        else                      pc_next = pc_f;
    end

    always_ff @(posedge clk) begin
        pc_f        <= pc_next;
        f_valid     <= can_fetch;
        ic_miss_req <= 1'b0;
        if (f_miss) begin
            miss_q      <= 1'b1;
            miss_pc     <= pc_f;
            ic_miss_req <= 1'b1;
        end else if (miss_q) begin
            if (redir_q) miss_pc <= redir_pc;
            if (ic_miss_done) begin
                miss_q  <= 1'b0;
                f_valid <= 1'b0;
                pc_f    <= redir_q ? redir_pc : miss_pc;
            end
        end
        if (rst) begin
            pc_f <= RESET_PC; f_valid <= 1'b0; miss_q <= 1'b0; ic_miss_req <= 1'b0;
        end
    end
    // the request is registered, so remember which line it was for
    always_ff @(posedge clk) if (f_miss) ic_miss_addr <= pc_f;
    assign ic_pc_next = pc_next;
    assign ic_pc_f    = pc_f;

    // Fetch queue: decouples I$/BTB timing from the back-end stall
    localparam int FQ_W = 32 + 30 + 30 + 1 + 1 + 2;
    (* ram_style = "distributed" *) logic [FQ_W-1:0] fq [0:3];
    logic [1:0] fq_wp, fq_rp;
    logic       d_pop;
    always_ff @(posedge clk)
        if (f_push) fq[fq_wp] <= {ic_data, pc_f[31:2], btb_q[31:2], f_pt, f_btb_hit, f_ctr};
    always_ff @(posedge clk) begin
        if (rst | redir_q) begin
            fq_wp <= '0; fq_rp <= '0; fq_cnt <= '0;
        end else begin
            if (f_push) fq_wp <= fq_wp + 1'b1;
            if (d_pop)  fq_rp <= fq_rp + 1'b1;
            fq_cnt <= fq_cnt + {2'b0, f_push} - {2'b0, d_pop};
        end
    end

    // =====================================================================
    // D : decode, register read, hazards
    // =====================================================================
    wire              d_valid = fq_cnt != 0;
    wire [FQ_W-1:0]   d_ent   = fq[fq_rp];
    wire [31:0]       d_ir    = d_ent[FQ_W-1 -: 32];
    wire [31:0]       d_pc    = {d_ent[34 +: 30], 2'b00};
    wire [31:0]       d_ptgt  = {d_ent[4 +: 30], 2'b00};
    wire              d_pt    = d_ent[3];
    wire              d_bhit  = d_ent[2];
    wire [1:0]        d_ctr   = d_ent[1:0];

    wire [6:0] op  = d_ir[6:0];
    wire [2:0] f3  = d_ir[14:12];
    wire [6:0] f7  = d_ir[31:25];
    wire [4:0] rs1 = d_ir[19:15];
    wire [4:0] rs2 = d_ir[24:20];
    wire [4:0] rd  = d_ir[11:7];

    wire [31:0] imm_i = {{20{d_ir[31]}}, d_ir[31:20]};
    wire [31:0] imm_s = {{20{d_ir[31]}}, d_ir[31:25], d_ir[11:7]};
    wire [31:0] imm_b = {{19{d_ir[31]}}, d_ir[31], d_ir[7], d_ir[30:25], d_ir[11:8], 1'b0};
    wire [31:0] imm_u = {d_ir[31:12], 12'b0};
    wire [31:0] imm_j = {{11{d_ir[31]}}, d_ir[31], d_ir[19:12], d_ir[20], d_ir[30:21], 1'b0};

    function automatic logic csr_known(input logic [11:0] a);
        case (a)
            12'h300, 12'h301, 12'h304, 12'h305, 12'h340, 12'h341, 12'h342, 12'h343, 12'h344,
            12'hB00, 12'hB02, 12'hB80, 12'hB82, 12'hC00, 12'hC01, 12'hC02,
            12'hC80, 12'hC81, 12'hC82, 12'hF11, 12'hF12, 12'hF13, 12'hF14, 12'h310: csr_known = 1'b1;
            default: csr_known = 1'b0;
        endcase
    endfunction

    logic d_lui, d_auipc, d_jal, d_jalr, d_br, d_load, d_store, d_opimm, d_op;
    logic d_mul, d_div, d_csr, d_fencei, d_mret, d_ecall, d_ebreak, d_ill, d_nop;
    logic d_use1, d_use2, d_we;
    always_comb begin
        d_lui   = op == 7'h37;
        d_auipc = op == 7'h17;
        d_jal   = op == 7'h6F;
        d_jalr  = op == 7'h67 && f3 == 3'd0;
        d_br    = op == 7'h63 && f3[2:1] != 2'b01;
        d_load  = op == 7'h03 && f3 != 3'd3 && f3 < 3'd6;
        d_store = op == 7'h23 && f3 < 3'd3;
        d_opimm = op == 7'h13 && (f3 == 3'd1 ? f7 == 7'h00 :
                                  f3 == 3'd5 ? (f7 == 7'h00 || f7 == 7'h20) : 1'b1);
        d_op    = op == 7'h33 && (f7 == 7'h00 || (f7 == 7'h20 && (f3 == 3'd0 || f3 == 3'd5)));
        d_mul   = op == 7'h33 && f7 == 7'h01 && ~f3[2];
        d_div   = op == 7'h33 && f7 == 7'h01 &&  f3[2];
        d_fencei= op == 7'h0F && f3 == 3'd1;
        d_nop   = (op == 7'h0F && f3 == 3'd0) || d_ir == 32'h1050_0073;     // fence, wfi
        d_mret  = d_ir == 32'h3020_0073;
        d_ecall = d_ir == 32'h0000_0073;
        d_ebreak= d_ir == 32'h0010_0073;
        // writes to read-only CSRs are illegal
        d_csr   = op == 7'h73 && f3[1:0] != 2'd0 && csr_known(d_ir[31:20]) &&
                  !(d_ir[31:30] == 2'b11 && (f3[1:0] == 2'd1 || rs1 != 0));
        d_ill   = ~(d_lui | d_auipc | d_jal | d_jalr | d_br | d_load | d_store | d_opimm |
                    d_op | d_mul | d_div | d_fencei | d_nop | d_mret | d_ecall | d_ebreak | d_csr);
        d_use1  = d_jalr | d_br | d_load | d_store | d_opimm | d_op | d_mul | d_div | (d_csr & ~f3[2]);
        d_use2  = d_br | d_store | d_op | d_mul | d_div;
        d_we    = (d_lui | d_auipc | d_jal | d_jalr | d_load | d_opimm | d_op | d_mul | d_div | d_csr)
                  & (rd != 0);
    end

    // Register file with write-through from W
    logic        w_valid, w_we;
    logic [4:0]  w_rd;
    logic [31:0] w_res;
    (* ram_style = "distributed" *) logic [31:0] rf [0:31];
    initial for (int i = 0; i < 32; i++) rf[i] = 32'd0;
    always @(posedge clk) if (w_we) rf[w_rd] <= w_res;
    wire [31:0] rf1 = (w_we && w_rd == rs1) ? w_res : rf[rs1];
    wire [31:0] rf2 = (w_we && w_rd == rs2) ? w_res : rf[rs2];

    // Interrupts are attached to the instruction in D and taken in M like a trap
    logic       irq_q;
    logic [3:0] irq_cause;

    // =====================================================================
    // X registers
    // =====================================================================
    logic        x_valid, x_we, x_alt_sel, x_sub, x_sra;
    logic        x_br, x_jal, x_jalr, x_load, x_store, x_mul, x_div, x_csr, x_fencei, x_mret;
    logic        x_exc, x_pt, x_bhit;
    logic [1:0]  x_ctr;
    logic [4:0]  x_cause;
    logic [31:0] x_tval;
    logic [2:0]  x_f3, x_alu;
    logic [4:0]  x_rd, x_zimm;
    logic [11:0] x_csra;
    logic [31:0] x_pc, x_pc4, x_btgt, x_alt, x_ptgt, x_off, x_v1, x_v2;
    logic [1:0]  x_fwd1, x_fwd2;            // 1: from M, 2: from W, 0: register value

    logic        m_valid, m_we;
    logic [4:0]  m_rd;
    wire         x_late = x_load | x_mul | x_div | x_csr;

    wire haz1_x = x_valid & x_we & (x_rd == rs1) & d_use1;
    wire haz2_x = x_valid & x_we & (x_rd == rs2) & d_use2;
    wire haz1_m = m_valid & m_we & (m_rd == rs1) & d_use1;
    wire haz2_m = m_valid & m_we & (m_rd == rs2) & d_use2;
    wire stall_d = x_late & (haz1_x | haz2_x);

    wire kill   = redir_q | m_redirect;     // younger than the redirecting instruction
    assign d_pop = d_valid & ~stall_d & adv & ~kill;

    wire d_exc = irq_q | d_ill | d_ecall | d_ebreak;

    always_ff @(posedge clk) begin
        if (adv) begin
            x_valid  <= d_pop;
            x_we     <= d_we & ~d_exc;
            x_rd     <= rd;
            x_f3     <= f3;
            x_alu    <= (d_op | d_opimm) ? f3 : ALU_ADD;
            x_sub    <= d_op & f7[5];
            x_sra    <= f7[5];
            x_br     <= d_br   & ~d_exc;
            x_jal    <= d_jal  & ~d_exc;
            x_jalr   <= d_jalr & ~d_exc;
            x_load   <= d_load & ~d_exc;
            x_store  <= d_store & ~d_exc;
            x_mul    <= d_mul  & ~d_exc;
            x_div    <= d_div  & ~d_exc;
            x_csr    <= d_csr  & ~d_exc;
            x_fencei <= d_fencei & ~d_exc;
            x_mret   <= d_mret & ~d_exc;
            x_exc    <= d_exc;
            x_cause  <= irq_q ? {1'b1, irq_cause} : d_ill ? 5'd2 : d_ecall ? 5'd11 : 5'd3;
            x_tval   <= irq_q ? 32'd0 : d_ill ? d_ir : d_ebreak ? d_pc : 32'd0;
            x_pc     <= d_pc;
            x_pc4    <= d_pc + 32'd4;
            x_btgt   <= d_pc + (d_jal ? imm_j : imm_b);
            x_alt_sel<= d_lui | d_auipc | d_jal | d_jalr;
            x_alt    <= d_lui ? imm_u : d_auipc ? d_pc + imm_u : d_pc + 32'd4;
            x_off    <= d_store ? imm_s : imm_i;
            x_csra   <= d_ir[31:20];
            x_zimm   <= rs1;
            x_pt     <= d_pt;
            x_bhit   <= d_bhit;
            x_ctr    <= d_ctr;
            x_ptgt   <= d_ptgt;
            x_v1     <= rf1;
            x_v2     <= d_opimm ? imm_i : rf2;
            x_fwd1   <= haz1_x ? 2'd1 : haz1_m ? 2'd2 : 2'd0;
            x_fwd2   <= haz2_x ? 2'd1 : haz2_m ? 2'd2 : 2'd0;
        end else if (redir_q) begin
            // The redirect lasts one cycle, but its source can be stalling in M (a load or
            // multiply that a BTB alias predicted as a jump). Drop the wrong-path
            // instruction in X now, or it would survive the flush.
            x_valid  <= 1'b0;
        end
        if (rst) x_valid <= 1'b0;
    end

    // =====================================================================
    // X : execute
    // =====================================================================
    logic [31:0] m_res;
    wire [31:0] a = x_fwd1[0] ? m_res : x_fwd1[1] ? w_res : x_v1;
    wire [31:0] b = x_fwd2[0] ? m_res : x_fwd2[1] ? w_res : x_v2;

    wire [31:0] x_addr = a + x_off;         // load / store / jalr
    assign dc_x_addr = x_addr;

    wire        cmp_uns = x_br ? x_f3[1] : x_alu[0];
    wire        cmp_eq  = a == b;
    wire        cmp_lt  = $signed({~cmp_uns & a[31], a}) < $signed({~cmp_uns & b[31], b});
    wire        br_cond = (x_f3[2] ? cmp_lt : cmp_eq) ^ x_f3[0];

    // one right shifter, left shifts go through bit reversal
    logic [31:0] sh_in, sh_out, sh_res;
    always_comb begin
        for (int i = 0; i < 32; i++) sh_in[i] = (x_alu == ALU_SLL) ? a[31-i] : a[i];
        sh_out = $signed({x_sra & (x_alu == ALU_SR) & a[31], sh_in}) >>> b[4:0];
        for (int i = 0; i < 32; i++) sh_res[i] = (x_alu == ALU_SLL) ? sh_out[31-i] : sh_out[i];
    end

    logic [31:0] alu;
    always_comb begin
        case (x_alu)
            ALU_ADD:           alu = x_sub ? a - b : a + b;
            ALU_SLL, ALU_SR:   alu = sh_res;
            ALU_SLT, ALU_SLTU: alu = {31'd0, cmp_lt};
            ALU_XOR:           alu = a ^ b;
            ALU_OR:            alu = a | b;
            default:           alu = a & b;
        endcase
    end

    wire        x_ctl   = x_br | x_jal | x_jalr;
    wire        x_taken = x_jal | x_jalr | (x_br & br_cond);
    wire [31:0] x_jtgt  = {x_addr[31:1], 1'b0};
    // A predicted-taken branch with the wrong target (BTB alias) is replayed with its
    // BTB entry dropped. With that case gone, the prediction bit alone says where a
    // mispredicted branch must go, and the comparator stays out of the redirect mux.
    wire        x_tgtbad = x_ptgt != x_btgt;
    wire        x_replay = x_br & x_pt & x_tgtbad;
    wire        x_mis_j  = ~x_pt | (x_ptgt != x_jtgt);
    wire        x_mis_b  = x_jal ? (~x_pt | x_tgtbad) : (x_br & br_cond) != x_pt;
    wire        x_misp   = (x_jalr ? x_mis_j : x_mis_b) | x_replay;
    wire        x_go     = x_valid & ~kill;             // X instruction is on the right path
    wire        x_commit = x_go & ~x_replay;            // and really moves to M

    // misaligned data access / jump target
    wire x_lsmis = (x_load | x_store) &
                   ((x_f3[1:0] == 2'd1 & x_addr[0]) | (x_f3[1:0] == 2'd2 & (x_addr[1:0] != 0)));
    wire x_jmis  = x_jalr ? x_addr[1] : (x_taken & x_btgt[1]);

    // BTB update: registered. Allocate on taken, train on every hit.
    logic [31:0] bu_tgt;
    logic        bu_en, bu_val, bu_taken, bu_hit, bu_unc;
    logic [1:0]  bu_ctr;
    logic [31:0] bu_pc;
    always_ff @(posedge clk) begin
        bu_en    <= adv & x_go & (x_ctl ? (x_taken | x_bhit) : x_pt);
        bu_val   <= ~x_replay;
        bu_taken <= x_ctl & x_taken;
        bu_unc   <= x_jal | x_jalr;
        bu_hit   <= x_bhit;
        bu_ctr   <= x_ctr;
        bu_pc    <= x_pc;
        bu_tgt   <= x_jalr ? x_jtgt : x_btgt;
        if (rst) bu_en <= 1'b0;
    end
    always_comb begin : btb_train
        logic [1:0] c;
        if (bu_unc)              c = 2'd3;
        else if (~bu_hit)        c = 2'd2;
        else if (bu_taken)       c = (bu_ctr == 2'd3) ? 2'd3 : bu_ctr + 2'd1;
        else                     c = (bu_ctr == 2'd0) ? 2'd0 : bu_ctr - 2'd1;
        btb_we = bu_en;
        btb_wa = bu_pc[BTB_LOG2+1:2];
        btb_wd = {bu_val, bu_pc[BTB_LOG2+2 +: BTAG_W], bu_tgt[31:2], c};
    end

    // =====================================================================
    // M registers
    // =====================================================================
    logic        m_load, m_store, m_mul, m_div, m_csr, m_fencei, m_mret, m_exc;
    logic [2:0]  m_f3;
    logic [3:0]  m_be;
    logic [4:0]  m_cause, m_zimm;
    logic [11:0] m_csra;
    logic [31:0] m_pc, m_pc4, m_addr, m_wdata, m_tval, m_a, m_b;
    logic [31:0] slow_res;
    logic        slow_done;

    always_ff @(posedge clk) begin
        if (adv) begin
            m_valid  <= x_commit;
            m_we     <= x_we;
            m_rd     <= x_rd;
            m_f3     <= x_f3;
            m_load   <= x_load  & ~x_lsmis;
            m_store  <= x_store & ~x_lsmis;
            m_mul    <= x_mul;
            m_div    <= x_div;
            m_csr    <= x_csr;
            m_fencei <= x_fencei;
            m_mret   <= x_mret;
            m_exc    <= x_exc | x_lsmis | x_jmis;
            m_cause  <= x_exc ? x_cause : x_jmis ? 5'd0 : x_load ? 5'd4 : 5'd6;
            m_tval   <= x_exc ? x_tval : (x_br | x_jal) ? x_btgt : x_jalr ? x_jtgt : x_addr;
            m_res    <= x_alt_sel ? x_alt : alu;
            m_addr   <= x_addr;
            m_a      <= a;
            m_b      <= b;
            m_pc     <= x_pc;
            m_pc4    <= x_pc4;
            m_csra   <= x_csra;
            m_zimm   <= x_zimm;
            case (x_f3[1:0])
                2'd0:    begin m_be <= 4'b0001 << x_addr[1:0];        m_wdata <= {4{b[7:0]}};  end
                2'd1:    begin m_be <= x_addr[1] ? 4'b1100 : 4'b0011; m_wdata <= {2{b[15:0]}}; end
                default: begin m_be <= 4'b1111;                       m_wdata <= b;            end
            endcase
        end
        if (rst) m_valid <= 1'b0;
    end

    always_ff @(posedge clk) begin
        redir_q  <= m_redirect | (adv & x_go & x_misp);
        redir_pc <= m_redirect ? m_redirect_pc :
                    x_jalr     ? x_jtgt :
                    x_replay   ? x_pc :
                    (x_jal | (x_br & ~x_pt)) ? x_btgt : x_pc4;
        if (rst) redir_q <= 1'b0;
    end

    // =====================================================================
    // M : memory, long operations, CSRs, traps
    // =====================================================================
    wire m_ok     = m_valid & ~m_exc;
    wire m_cached = m_addr[31:30] == 2'b00;
    wire m_local  = m_addr[31:30] == 2'b01;

    assign dc_adv      = adv;
    assign dc_m_addr   = m_addr;
    assign dc_m_load   = m_ok & m_load  & m_cached;
    assign dc_m_store  = m_ok & m_store & m_cached;
    assign dc_m_be     = m_be;
    assign dc_m_wdata  = m_wdata;
    assign dc_alt_sel  = ~m_cached;
    assign dc_alt_data = slow_res;

    // ---- multiplier: operands -> partial products -> sum (2 cycles in M)
    logic        mul_c1;
    logic signed [33:0] pp_ll, pp_lh, pp_hl, pp_hh;
    wire signed [16:0] ma_h = {(m_f3[1:0] == 2'd1 || m_f3[1:0] == 2'd2) & m_a[31], m_a[31:16]};
    wire signed [16:0] mb_h = {(m_f3[1:0] == 2'd1) & m_b[31], m_b[31:16]};
    wire signed [16:0] ma_l = {1'b0, m_a[15:0]};
    wire signed [16:0] mb_l = {1'b0, m_b[15:0]};
    always_ff @(posedge clk) begin
        pp_ll <= ma_l * mb_l;
        pp_lh <= ma_l * mb_h;
        pp_hl <= ma_h * mb_l;
        pp_hh <= ma_h * mb_h;
        mul_c1 <= m_ok & m_mul & ~mul_c1;
        if (rst) mul_c1 <= 1'b0;
    end
    wire signed [34:0] pp_mid = pp_lh + pp_hl;
    wire [63:0] prod = {pp_hh[31:0], pp_ll[31:0]} + {{13{pp_mid[34]}}, pp_mid, 16'd0};
    wire [31:0] mul_res = (m_f3[1:0] == 2'd0) ? prod[31:0] : prod[63:32];

    // ---- divider: restoring, 1 bit/cycle, skips leading zero bytes
    logic        div_busy, div_fix;
    logic [5:0]  div_cnt;
    logic [31:0] div_q, div_r, div_d;
    logic        div_nq, div_nr;
    wire         div_s  = ~m_f3[0];
    wire [31:0]  abs_a  = (div_s & m_a[31]) ? -m_a : m_a;
    wire [31:0]  abs_b  = (div_s & m_b[31]) ? -m_b : m_b;
    wire [32:0]  div_t  = {div_r, div_q[31]} - {1'b0, div_d};

    // ---- CSR file
    logic        mst_mie, mst_mpie, mie_mt, mie_me;
    logic [31:0] mtvec, mscratch, mepc, mcause, mtval;
    logic [63:0] mcycle, minstret;
    logic [31:0] csr_rd, csr_wv;
    wire  [31:0] csr_src = m_f3[2] ? {27'd0, m_zimm} : m_a;
    always_comb begin
        case (m_csra)
            12'h300: csr_rd = {19'd0, 2'b11, 3'd0, mst_mpie, 3'd0, mst_mie, 3'd0};
            12'h301: csr_rd = 32'h4000_1100;                        // RV32 I M
            12'h304: csr_rd = {20'd0, mie_me, 3'd0, mie_mt, 7'd0};
            12'h305: csr_rd = mtvec;
            12'h340: csr_rd = mscratch;
            12'h341: csr_rd = mepc;
            12'h342: csr_rd = mcause;
            12'h343: csr_rd = mtval;
            12'h344: csr_rd = {20'd0, irq_ext, 3'd0, irq_timer, 7'd0};
            12'hB00, 12'hC00: csr_rd = mcycle[31:0];
            12'hB80, 12'hC80: csr_rd = mcycle[63:32];
            12'hB02, 12'hC02: csr_rd = minstret[31:0];
            12'hB82, 12'hC82: csr_rd = minstret[63:32];
            12'hC01: csr_rd = mtime[31:0];
            12'hC81: csr_rd = mtime[63:32];
            default: csr_rd = 32'd0;
        endcase
        case (m_f3[1:0])
            2'd1:    csr_wv = csr_src;
            2'd2:    csr_wv = slow_res |  csr_src;
            default: csr_wv = slow_res & ~csr_src;
        endcase
    end
    wire m_csr_wr = m_csr & (m_f3[1:0] == 2'd1 | m_zimm != 0);

    // ---- everything that is not a cached access or a multiply
    wire m_io    = (m_load | m_store) & ~m_cached;
    wire m_post  = m_store & m_local;               // posted, no wait
    wire m_slow  = m_div | m_csr | m_fencei | (m_io & ~m_post);
    logic slow_run;                                 // operation issued, waiting

    assign stall_m = dc_m_stall | (m_ok & ((m_slow & ~slow_done) | (m_mul & ~mul_c1)));

    always_ff @(posedge clk) begin
        io_valid <= 1'b0;
        div_fix  <= 1'b0;
        if (adv) begin
            slow_done <= 1'b0;
            slow_run  <= 1'b0;
        end
        if (m_ok & m_post) begin
            io_valid <= 1'b1;                       // adv is guaranteed here
        end
        if (m_ok & m_slow & ~slow_done & ~slow_run) begin
            slow_run <= 1'b1;
            if (m_io) io_valid <= 1'b1;
            if (m_csr) begin
                slow_res  <= csr_rd;
                slow_done <= 1'b1;
            end
            if (m_fencei) begin
                dc_flush_req <= 1'b1;
            end
            if (m_div) begin
                div_busy <= 1'b1;
                div_r    <= 32'd0;
                div_d    <= abs_b;
                div_nq   <= div_s & (m_a[31] ^ m_b[31]) & (m_b != 0);
                div_nr   <= div_s & m_a[31];
                if (abs_a[31:8] == 0)       begin div_q <= {abs_a[ 7:0], 24'd0}; div_cnt <= 6'd8;  end
                else if (abs_a[31:16] == 0) begin div_q <= {abs_a[15:0], 16'd0}; div_cnt <= 6'd16; end
                else if (abs_a[31:24] == 0) begin div_q <= {abs_a[23:0],  8'd0}; div_cnt <= 6'd24; end
                else                        begin div_q <= abs_a;                div_cnt <= 6'd32; end
                // the skipped quotient bits are 1s when dividing by zero
                if (m_b == 0) begin div_q <= abs_a; div_cnt <= 6'd32; end
            end
        end
        if (io_ack) begin
            slow_res  <= io_rdata;
            slow_done <= 1'b1;
        end
        if (div_busy) begin
            div_r   <= div_t[32] ? {div_r[30:0], div_q[31]} : div_t[31:0];
            div_q   <= {div_q[30:0], ~div_t[32]};
            div_cnt <= div_cnt - 1'b1;
            if (div_cnt == 6'd1) begin
                div_busy <= 1'b0;
                div_fix  <= 1'b1;
            end
        end
        if (div_fix) begin
            slow_res  <= m_f3[1] ? (div_nr ? -div_r : div_r) : (div_nq ? -div_q : div_q);
            slow_done <= 1'b1;
        end
        if (dc_flush_done) begin                    // D$ clean, now drop the I$
            dc_flush_req <= 1'b0;
            ic_inval_req <= 1'b1;
        end
        if (ic_inval_ack) begin
            ic_inval_req <= 1'b0;
            slow_done    <= 1'b1;
        end
        if (rst) begin
            io_valid <= 1'b0; slow_done <= 1'b0; slow_run <= 1'b0;
            div_busy <= 1'b0; div_fix <= 1'b0;
            dc_flush_req <= 1'b0; ic_inval_req <= 1'b0;
        end
    end
    always_ff @(posedge clk) begin
        io_we    <= m_store;
        io_addr  <= m_addr;
        io_wdata <= m_wdata;
        io_be    <= m_be;
    end

    // ---- redirects from M
    wire m_trap = m_valid & m_exc;                  // never stalls
    always_comb begin
        m_redirect    = m_trap | (m_ok & adv & (m_mret | m_fencei | m_csr_wr));
        m_redirect_pc = m_trap ? {mtvec[31:2], 2'b00} : m_mret ? mepc : m_pc4;
    end

    always_ff @(posedge clk) begin
        mcycle <= mcycle + 1'b1;
        if (m_ok & adv) minstret <= minstret + 1'b1;
        irq_q     <= mst_mie & ((irq_timer & mie_mt) | (irq_ext & mie_me));
        irq_cause <= (irq_ext & mie_me) ? 4'd11 : 4'd7;

        if (m_ok & adv & m_csr_wr) begin
            case (m_csra)
                12'h300: begin mst_mie <= csr_wv[3]; mst_mpie <= csr_wv[7]; end
                12'h304: begin mie_mt <= csr_wv[7]; mie_me <= csr_wv[11]; end
                12'h305: mtvec    <= {csr_wv[31:2], 2'b00};
                12'h340: mscratch <= csr_wv;
                12'h341: mepc     <= {csr_wv[31:2], 2'b00};
                12'h342: mcause   <= csr_wv;
                12'h343: mtval    <= csr_wv;
                12'hB00: mcycle[31:0]    <= csr_wv;
                12'hB80: mcycle[63:32]   <= csr_wv;
                12'hB02: minstret[31:0]  <= csr_wv;
                12'hB82: minstret[63:32] <= csr_wv;
                default: ;
            endcase
        end
        if (m_ok & adv & m_mret) begin
            mst_mie  <= mst_mpie;
            mst_mpie <= 1'b1;
        end
        if (m_trap) begin
            mst_mpie <= mst_mie;
            mst_mie  <= 1'b0;
            mepc     <= m_pc;
            mcause   <= {m_cause[4], 27'd0, m_cause[3:0]};
            mtval    <= m_tval;
        end
        if (rst) begin
            mst_mie <= 1'b0; mst_mpie <= 1'b0; mie_mt <= 1'b0; mie_me <= 1'b0; irq_q <= 1'b0;
            mtvec <= RESET_PC; mscratch <= '0; mepc <= '0; mcause <= '0; mtval <= '0;
            mcycle <= '0; minstret <= '0;
        end
    end

    // =====================================================================
    // W
    // =====================================================================
    logic [31:0] ld;
    always_comb begin : load_align
        logic [7:0]  lb;
        logic [15:0] lh;
        lb = dc_m_rdata[8*m_addr[1:0] +: 8];
        lh = m_addr[1] ? dc_m_rdata[31:16] : dc_m_rdata[15:0];
        case (m_f3[1:0])
            2'd0:    ld = {{24{lb[7]  & ~m_f3[2]}}, lb};
            2'd1:    ld = {{16{lh[15] & ~m_f3[2]}}, lh};
            default: ld = dc_m_rdata;
        endcase
    end

    always_ff @(posedge clk) begin
        w_valid <= adv & m_ok;
        if (adv) begin
            w_we  <= m_ok & m_we;
            w_rd  <= m_rd;
            w_res <= m_load            ? ld :
                     m_mul             ? mul_res :
                     (m_div | m_csr)   ? slow_res : m_res;
        end
        if (rst) begin w_valid <= 1'b0; w_we <= 1'b0; end
    end

    logic [31:0] w_pc;
    logic        w_trap;
    always_ff @(posedge clk) begin
        if (adv) w_pc <= m_pc;
        w_trap <= m_trap & ~rst;
    end
    assign tr_valid = w_valid;
    assign tr_pc    = w_pc;
    assign tr_we    = w_we;
    assign tr_rd    = w_rd;
    assign tr_data  = w_res;
    assign tr_trap  = w_trap;

`ifdef VERILATOR
    // where the cycles go, read by the testbench
    logic [63:0] st_icmiss  /*verilator public_flat_rd*/ = 0;   // I$ refills
    logic [63:0] st_dcstall /*verilator public_flat_rd*/ = 0;   // cycles stalled on D$
    logic [63:0] st_dcmiss  /*verilator public_flat_rd*/ = 0;
    logic [63:0] st_loaduse /*verilator public_flat_rd*/ = 0;
    logic [63:0] st_muldiv  /*verilator public_flat_rd*/ = 0;
    logic [63:0] st_io      /*verilator public_flat_rd*/ = 0;
    logic [63:0] st_empty   /*verilator public_flat_rd*/ = 0;   // nothing to decode
    logic [63:0] st_misp    /*verilator public_flat_rd*/ = 0;
    logic [63:0] st_br      /*verilator public_flat_rd*/ = 0;
    logic [63:0] st_ret     /*verilator public_flat_rd*/ = 0;   // mispredicted jalr
    logic dc_st_q = 0;
    always_ff @(posedge clk) if (!rst) begin
        dc_st_q <= dc_m_stall;
        if (f_miss) st_icmiss <= st_icmiss + 1;
        if (dc_m_stall) st_dcstall <= st_dcstall + 1;
        if (dc_m_stall & ~dc_st_q) st_dcmiss <= st_dcmiss + 1;
        if (adv & d_valid & stall_d & ~kill) st_loaduse <= st_loaduse + 1;
        if (m_ok & stall_m & (m_mul | m_div)) st_muldiv <= st_muldiv + 1;
        if (m_ok & stall_m & m_io) st_io <= st_io + 1;
        if (adv & ~d_valid) st_empty <= st_empty + 1;
        if (adv & x_go & x_ctl) st_br <= st_br + 1;
        if (adv & x_go & x_misp) st_misp <= st_misp + 1;
        if (adv & x_go & x_misp & x_jalr) st_ret <= st_ret + 1;
    end
`endif
endmodule

`default_nettype wire

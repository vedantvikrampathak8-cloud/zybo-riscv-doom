// Direct-mapped write-back, write-allocate data cache. Blocking on a miss, but
// the dirty victim is parked in a one-line buffer and written out in the
// background, so a miss only costs the refill latency.
//
// Pipeline contract: x_addr is the address of the instruction in X. When `adv`
// is high that instruction moves to M and the lookup result is valid next cycle.
`default_nettype none

module dcache #(
    parameter int SIZE_LOG2 = 15,   // 32 KB
    parameter int LINE_LOG2 = 5
) (
    input  wire         clk,
    input  wire         rst,

    input  wire  [31:0] x_addr,
    input  wire         adv,

    input  wire  [31:0] m_addr,
    input  wire         m_load,     // valid cached load in M
    input  wire         m_store,    // valid cached store in M
    input  wire  [3:0]  m_be,
    input  wire  [31:0] m_wdata,
    output logic        m_stall,
    output logic [31:0] m_rdata,    // raw word, not aligned
    input  wire         alt_sel,    // return alt_data instead (uncached loads)
    input  wire  [31:0] alt_data,

    input  wire         flush_req,  // level: write back every dirty line
    output logic        flush_done, // pulse

    output logic        m_arvalid,
    input  wire         m_arready,
    output logic [31:0] m_araddr,
    output logic [3:0]  m_arlen,
    input  wire         m_rvalid,
    output logic        m_rready,
    input  wire  [63:0] m_rdata_axi,
    input  wire         m_rlast,
    output logic        m_awvalid,
    input  wire         m_awready,
    output logic [31:0] m_awaddr,
    output logic [3:0]  m_awlen,
    output logic        m_wvalid,
    input  wire         m_wready,
    output logic [63:0] m_wdata_axi,
    output logic        m_wlast,
    input  wire         m_bvalid,
    output logic        m_bready
);
    localparam int IDX_W  = SIZE_LOG2 - LINE_LOG2;
    localparam int TAG_W  = 30 - SIZE_LOG2;
    localparam int BEAT_W = LINE_LOG2 - 3;
    localparam int BEATS  = 1 << BEAT_W;
    localparam [3:0] AXI_LEN = BEATS - 1;

    typedef enum logic [3:0] {
        INIT, IDLE, MISS, COPY, FILL, REPLAY, FL_RD, FL_CHK, FL_NEXT, FL_WAIT
    } state_t;
    state_t state;

    wire [IDX_W-1:0] m_idx = m_addr[SIZE_LOG2-1:LINE_LOG2];
    wire [TAG_W-1:0] m_tag = m_addr[29:SIZE_LOG2];

    logic [IDX_W-1:0]  sweep;           // INIT and flush line counter
    logic              flushing;
    logic [BEAT_W-1:0] beat;            // refill beat
    logic [BEAT_W:0]   cp_cnt;          // victim copy counter
    logic [TAG_W-1:0]  vict_tag;
    logic              vict_valid;

    wire [IDX_W-1:0] op_idx = flushing ? sweep : m_idx;

    // ---- arrays ---------------------------------------------------------
    wire idle    = state == IDLE;
    wire fsm_rd  = ~idle;
    wire rd_en   = adv | fsm_rd;
    wire [SIZE_LOG2-1:3] rd_addr =
        idle              ? x_addr[SIZE_LOG2-1:3] :
        (state == REPLAY) ? m_addr[SIZE_LOG2-1:3] :
                            {op_idx, cp_cnt[BEAT_W-1:0]};

    wire fill_we = (state == FILL) & m_rvalid;
    wire tag_we  = (state == INIT) | (fill_we & m_rlast);

    logic [TAG_W:0] tag_q;
    ram_sdp #(.W(TAG_W+1), .AW(IDX_W)) u_tag (
        .clk, .we(tag_we),
        .waddr(state == INIT ? sweep : m_idx),
        .wdata(state == INIT ? {(TAG_W+1){1'b0}} : {1'b1, m_tag}),
        .re(rd_en), .raddr(rd_addr[SIZE_LOG2-1:LINE_LOG2]), .rdata(tag_q));

    wire hit     = tag_q == {1'b1, m_tag};
    wire req     = m_load | m_store;
    wire st_fire = m_store & idle & hit;
    assign m_stall = req & ~(idle & hit);

    wire [SIZE_LOG2-1:3] wr_addr = idle ? m_addr[SIZE_LOG2-1:3] : {m_idx, beat};
    wire [3:0] we0 = idle ? (m_be & {4{st_fire & ~m_addr[2]}}) : {4{fill_we}};
    wire [3:0] we1 = idle ? (m_be & {4{st_fire &  m_addr[2]}}) : {4{fill_we}};
    logic [31:0] q0, q1;
    ram_sdp_be #(.AW(SIZE_LOG2-3)) u_d0 (
        .clk, .we(we0), .waddr(wr_addr), .wdata(idle ? m_wdata : m_rdata_axi[31:0]),
        .re(rd_en), .raddr(rd_addr), .rdata(q0));
    ram_sdp_be #(.AW(SIZE_LOG2-3)) u_d1 (
        .clk, .we(we1), .waddr(wr_addr), .wdata(idle ? m_wdata : m_rdata_axi[63:32]),
        .re(rd_en), .raddr(rd_addr), .rdata(q1));

    // Dirty bits live in distributed RAM so they can be read combinationally.
    (* ram_style = "distributed" *) logic dirty [0:(1<<IDX_W)-1];
    initial for (int i = 0; i < (1<<IDX_W); i++) dirty[i] = 1'b0;
    wire  dirty_we = st_fire | (fill_we & m_rlast) | (state == FL_NEXT) | (state == INIT);
    always @(posedge clk)
        if (dirty_we) dirty[(state == INIT) ? sweep : op_idx] <= idle;
    wire  dirty_rd = dirty[op_idx];

    // ---- store -> next load bypass --------------------------------------
    logic        sb_valid;
    logic [29:0] sb_word;
    logic [3:0]  sb_be;
    logic [31:0] sb_data;
    always_ff @(posedge clk) begin
        if (adv) begin
            sb_valid <= st_fire;
            sb_word  <= m_addr[31:2];
            sb_be    <= m_be;
            sb_data  <= m_wdata;
        end
        if (rst) sb_valid <= 1'b0;
    end
    wire sb_match = sb_valid & (sb_word == m_addr[31:2]);
    always_comb begin
        for (int i = 0; i < 4; i++) begin
            if (alt_sel)                   m_rdata[8*i +: 8] = alt_data[8*i +: 8];
            else if (sb_match & sb_be[i])  m_rdata[8*i +: 8] = sb_data[8*i +: 8];
            else if (m_addr[2])            m_rdata[8*i +: 8] = q1[8*i +: 8];
            else                           m_rdata[8*i +: 8] = q0[8*i +: 8];
        end
    end

    // ---- victim write-back buffer ---------------------------------------
    logic [63:0]       wb_buf [0:BEATS-1];
    logic              wb_busy;
    logic [29:LINE_LOG2] wb_line;
    logic [BEAT_W-1:0] wb_beat;
    logic              wb_start;
    logic              cp_we;
    logic [BEAT_W-1:0] cp_wa;

    always_ff @(posedge clk) begin
        cp_we <= (state == COPY) & ~cp_cnt[BEAT_W];
        cp_wa <= cp_cnt[BEAT_W-1:0];
        if (cp_we) wb_buf[cp_wa] <= {q1, q0};
    end

    assign m_awlen     = AXI_LEN;
    assign m_awaddr    = {2'b00, wb_line, {LINE_LOG2{1'b0}}};
    assign m_wdata_axi = wb_buf[wb_beat];
    assign m_wlast     = &wb_beat;
    assign m_bready    = 1'b1;

    always_ff @(posedge clk) begin
        if (wb_start) begin
            wb_busy   <= 1'b1;
            m_awvalid <= 1'b1;
            m_wvalid  <= 1'b1;
            wb_beat   <= '0;
        end else begin
            if (m_awready) m_awvalid <= 1'b0;
            if (m_wvalid & m_wready) begin
                wb_beat <= wb_beat + 1'b1;
                if (m_wlast) m_wvalid <= 1'b0;
            end
            if (m_bvalid) wb_busy <= 1'b0;
        end
        if (rst) begin
            wb_busy <= 1'b0; m_awvalid <= 1'b0; m_wvalid <= 1'b0;
        end
    end

    // ---- main FSM --------------------------------------------------------
    assign m_arlen  = AXI_LEN;
    assign m_araddr = {2'b00, m_addr[29:LINE_LOG2], {LINE_LOG2{1'b0}}};
    assign m_rready = state == FILL;

    wire need_wb = vict_valid & dirty_rd;

    always_ff @(posedge clk) begin
        flush_done <= 1'b0;
        wb_start   <= 1'b0;
        if (m_arready) m_arvalid <= 1'b0;
        case (state)
            INIT: begin
                sweep <= sweep + 1'b1;
                if (&sweep) state <= IDLE;
            end
            IDLE: begin
                beat   <= '0;
                cp_cnt <= '0;
                vict_valid <= tag_q[TAG_W];
                vict_tag   <= tag_q[TAG_W-1:0];
                if (req & ~hit) state <= MISS;
                else if (flush_req & ~flush_done) begin
                    flushing <= 1'b1;
                    sweep    <= '0;
                    state    <= FL_RD;
                end
            end
            // Wait if the buffer is needed and occupied, or if it holds the very
            // line being fetched (memory would still return the stale copy).
            MISS: if (~(wb_busy | wb_start) |
                      (~need_wb & (wb_line != m_addr[29:LINE_LOG2]))) begin
                m_arvalid <= 1'b1;
                state     <= need_wb ? COPY : FILL;
            end
            COPY: begin
                cp_cnt <= cp_cnt + 1'b1;
                if (cp_cnt[BEAT_W] ) begin
                    wb_line  <= {vict_tag, op_idx};
                    wb_start <= 1'b1;
                    state    <= flushing ? FL_NEXT : FILL;
                end
            end
            FILL: if (m_rvalid) begin
                beat <= beat + 1'b1;
                if (m_rlast) state <= REPLAY;
            end
            REPLAY: state <= IDLE;

            FL_RD: begin                       // tag read for `sweep`
                cp_cnt <= '0;
                state  <= FL_CHK;
            end
            FL_CHK: begin
                vict_tag <= tag_q[TAG_W-1:0];
                if (~(tag_q[TAG_W] & dirty_rd)) state <= FL_NEXT;
                else if (~(wb_busy | wb_start)) state <= COPY;
            end
            FL_NEXT: begin                     // clears dirty[sweep]
                cp_cnt <= '0;
                sweep  <= sweep + 1'b1;
                state  <= (&sweep) ? FL_WAIT : FL_RD;
            end
            FL_WAIT: if (~(wb_busy | wb_start)) begin
                flushing   <= 1'b0;
                flush_done <= 1'b1;
                state      <= REPLAY;
            end
            default: state <= INIT;
        endcase
        if (rst) begin
            state <= INIT; sweep <= '0; flushing <= 1'b0;
            m_arvalid <= 1'b0; wb_start <= 1'b0; flush_done <= 1'b0;
        end
    end
endmodule

`default_nettype wire

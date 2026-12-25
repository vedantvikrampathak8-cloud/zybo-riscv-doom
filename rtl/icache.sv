// Direct-mapped instruction cache, blocking, 64-bit AXI refill.
// The core presents pc_next every cycle; hit/data for it are valid the cycle after.
`default_nettype none

module icache #(
    parameter int SIZE_LOG2 = 14,   // 16 KB
    parameter int LINE_LOG2 = 5     // 32-byte lines
) (
    input  wire         clk,
    input  wire         rst,

    input  wire  [31:0] pc_next,    // address looked up this cycle
    input  wire  [31:0] pc_f,       // address whose result is on the outputs now
    output logic        hit,
    output logic [31:0] data,

    input  wire         miss_req,   // pulse, line address latched
    input  wire  [31:0] miss_addr,
    output logic        miss_done,  // pulse
    output logic        ready,      // idle, lookups are meaningful

    input  wire         inval_req,  // level, held until inval_ack
    output logic        inval_ack,

    output logic        m_arvalid,
    input  wire         m_arready,
    output logic [31:0] m_araddr,
    output logic [3:0]  m_arlen,
    input  wire         m_rvalid,
    output logic        m_rready,
    input  wire  [63:0] m_rdata,
    input  wire         m_rlast
);
    localparam int IDX_W = SIZE_LOG2 - LINE_LOG2;
    localparam int TAG_W = 30 - SIZE_LOG2;          // cached region is 0x0000_0000-0x3FFF_FFFF
    localparam int BEAT_W = LINE_LOG2 - 3;
    localparam [3:0] AXI_LEN = (1 << BEAT_W) - 1;

    typedef enum logic [1:0] {INIT, IDLE, AR, FILL} state_t;
    state_t state;

    logic [IDX_W-1:0]  sweep;
    logic [29:0]       line;        // latched miss address
    logic [BEAT_W-1:0] beat;
    logic              pend;        // miss request waiting for IDLE

    wire fill_we = (state == FILL) & m_rvalid;
    wire tag_we  = (state == INIT) | (fill_we & m_rlast);

    logic [TAG_W:0] tag_q;
    ram_sdp #(.W(TAG_W+1), .AW(IDX_W)) u_tag (
        .clk, .we(tag_we),
        .waddr(state == INIT ? sweep : line[SIZE_LOG2-1:LINE_LOG2]),
        .wdata(state == INIT ? {(TAG_W+1){1'b0}} : {1'b1, line[29:SIZE_LOG2]}),
        .re(1'b1), .raddr(pc_next[SIZE_LOG2-1:LINE_LOG2]), .rdata(tag_q));

    logic [63:0] data_q;
    ram_sdp #(.W(64), .AW(SIZE_LOG2-3)) u_data (
        .clk, .we(fill_we), .waddr({line[SIZE_LOG2-1:LINE_LOG2], beat}), .wdata(m_rdata),
        .re(1'b1), .raddr(pc_next[SIZE_LOG2-1:3]), .rdata(data_q));

    assign hit  = tag_q == {1'b1, pc_f[29:SIZE_LOG2]};
    assign data = pc_f[2] ? data_q[63:32] : data_q[31:0];

    assign ready    = state == IDLE;
    assign m_arlen  = AXI_LEN;
    assign m_araddr = {2'b00, line[29:LINE_LOG2], {LINE_LOG2{1'b0}}};
    assign m_rready = state == FILL;

    always_ff @(posedge clk) begin
        miss_done <= 1'b0;
        inval_ack <= 1'b0;
        if (miss_req) begin
            line <= miss_addr[29:0];
            pend <= 1'b1;
        end
        case (state)
            INIT: begin
                sweep <= sweep + 1'b1;
                if (&sweep) state <= IDLE;
            end
            IDLE: begin
                beat <= '0;
                if (miss_req | pend) begin
                    pend      <= 1'b0;
                    m_arvalid <= 1'b1;
                    state     <= AR;
                end else if (inval_req & ~inval_ack) begin
                    inval_ack <= 1'b1;
                    sweep     <= '0;
                    state     <= INIT;
                end
            end
            AR: if (m_arready) begin
                m_arvalid <= 1'b0;
                state     <= FILL;
            end
            FILL: if (m_rvalid) begin
                beat <= beat + 1'b1;
                if (m_rlast) begin
                    miss_done <= 1'b1;
                    state     <= IDLE;
                end
            end
        endcase
        if (rst) begin
            state     <= INIT;
            sweep     <= '0;
            pend      <= 1'b0;
            m_arvalid <= 1'b0;
            miss_done <= 1'b0;
            inval_ack <= 1'b0;
        end
    end
endmodule

`default_nettype wire

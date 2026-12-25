// CPU + caches + video + timer + GPIO. Vendor-neutral: everything that needs a
// Xilinx primitive or the PS is in zybo_top.sv, so this file simulates as is.
//
//   0x4000_0000  framebuffer page 0, 320x200x8, write only
//   0x4001_0000  framebuffer page 1
//   0x4010_0000  palette, 256 x 0x00RRGGBB, write only
//   0x4020_0000  registers (see below)
`default_nettype none

module soc #(
    parameter int    CLK_HZ       = 100_000_000,
    parameter [31:0] RESET_PC     = 32'h1000_0000,
    parameter int    IC_SIZE_LOG2 = 14,
    parameter int    DC_SIZE_LOG2 = 15,
    parameter int    LINE_LOG2    = 5
) (
    input  wire         clk,
    input  wire         rst,
    input  wire         pclk,
    input  wire         prst,

    // I$ refill, 64-bit read
    output logic        i_arvalid,
    input  wire         i_arready,
    output logic [31:0] i_araddr,
    output logic [3:0]  i_arlen,
    input  wire         i_rvalid,
    output logic        i_rready,
    input  wire  [63:0] i_rdata,
    input  wire         i_rlast,

    // D$ refill and write-back, 64-bit
    output logic        d_arvalid,
    input  wire         d_arready,
    output logic [31:0] d_araddr,
    output logic [3:0]  d_arlen,
    input  wire         d_rvalid,
    output logic        d_rready,
    input  wire  [63:0] d_rdata,
    input  wire         d_rlast,
    output logic        d_awvalid,
    input  wire         d_awready,
    output logic [31:0] d_awaddr,
    output logic [3:0]  d_awlen,
    output logic        d_wvalid,
    input  wire         d_wready,
    output logic [63:0] d_wdata,
    output logic        d_wlast,
    input  wire         d_bvalid,
    output logic        d_bready,

    // PS peripherals, 32-bit single beats
    output logic        p_arvalid,
    input  wire         p_arready,
    output logic [31:0] p_addr,         // shared by AR and AW
    input  wire         p_rvalid,
    output logic        p_rready,
    input  wire  [31:0] p_rdata,
    output logic        p_awvalid,
    input  wire         p_awready,
    output logic        p_wvalid,
    input  wire         p_wready,
    output logic [31:0] p_wdata,
    output logic [3:0]  p_wstrb,
    input  wire         p_bvalid,
    output logic        p_bready,

    input  wire  [3:0]  btn,
    input  wire  [3:0]  sw,
    output logic [3:0]  led,

    output logic [7:0]  vid_r, vid_g, vid_b,
    output logic        vid_de, vid_hs, vid_vs,

    output logic        tr_valid,
    output logic [31:0] tr_pc,
    output logic        tr_we,
    output logic [4:0]  tr_rd,
    output logic [31:0] tr_data,
    output logic        tr_trap
);
    logic [31:0] ic_pc_next, ic_pc_f, ic_data, ic_miss_addr;
    logic        ic_hit, ic_miss_req, ic_miss_done, ic_ready, ic_inval_req, ic_inval_ack;
    logic [31:0] dc_x_addr, dc_m_addr, dc_m_wdata, dc_m_rdata, dc_alt_data;
    logic [3:0]  dc_m_be;
    logic        dc_adv, dc_m_load, dc_m_store, dc_m_stall, dc_alt_sel, dc_flush_req, dc_flush_done;
    logic        io_valid, io_we, io_ack;
    logic [31:0] io_addr, io_wdata, io_rdata;
    logic [3:0]  io_be;
    logic [63:0] mtime, mtimecmp;
    logic        irq_timer;

    rv_core #(.RESET_PC(RESET_PC)) u_core (
        .clk, .rst,
        .ic_pc_next, .ic_pc_f, .ic_hit, .ic_data, .ic_miss_req, .ic_miss_addr,
        .ic_miss_done, .ic_ready, .ic_inval_req, .ic_inval_ack,
        .dc_x_addr, .dc_adv, .dc_m_addr, .dc_m_load, .dc_m_store, .dc_m_be, .dc_m_wdata,
        .dc_m_stall, .dc_m_rdata, .dc_alt_sel, .dc_alt_data, .dc_flush_req, .dc_flush_done,
        .io_valid, .io_we, .io_addr, .io_wdata, .io_be, .io_ack, .io_rdata,
        .irq_timer, .irq_ext(1'b0), .mtime,
        .tr_valid, .tr_pc, .tr_we, .tr_rd, .tr_data, .tr_trap);

    icache #(.SIZE_LOG2(IC_SIZE_LOG2), .LINE_LOG2(LINE_LOG2)) u_ic (
        .clk, .rst, .pc_next(ic_pc_next), .pc_f(ic_pc_f), .hit(ic_hit), .data(ic_data),
        .miss_req(ic_miss_req), .miss_addr(ic_miss_addr), .miss_done(ic_miss_done),
        .ready(ic_ready), .inval_req(ic_inval_req), .inval_ack(ic_inval_ack),
        .m_arvalid(i_arvalid), .m_arready(i_arready), .m_araddr(i_araddr), .m_arlen(i_arlen),
        .m_rvalid(i_rvalid), .m_rready(i_rready), .m_rdata(i_rdata), .m_rlast(i_rlast));

    dcache #(.SIZE_LOG2(DC_SIZE_LOG2), .LINE_LOG2(LINE_LOG2)) u_dc (
        .clk, .rst, .x_addr(dc_x_addr), .adv(dc_adv),
        .m_addr(dc_m_addr), .m_load(dc_m_load), .m_store(dc_m_store), .m_be(dc_m_be),
        .m_wdata(dc_m_wdata), .m_stall(dc_m_stall), .m_rdata(dc_m_rdata),
        .alt_sel(dc_alt_sel), .alt_data(dc_alt_data),
        .flush_req(dc_flush_req), .flush_done(dc_flush_done),
        .m_arvalid(d_arvalid), .m_arready(d_arready), .m_araddr(d_araddr), .m_arlen(d_arlen),
        .m_rvalid(d_rvalid), .m_rready(d_rready), .m_rdata_axi(d_rdata), .m_rlast(d_rlast),
        .m_awvalid(d_awvalid), .m_awready(d_awready), .m_awaddr(d_awaddr), .m_awlen(d_awlen),
        .m_wvalid(d_wvalid), .m_wready(d_wready), .m_wdata_axi(d_wdata), .m_wlast(d_wlast),
        .m_bvalid(d_bvalid), .m_bready(d_bready));

    // ---- on-chip IO: one register stage, then decode ----------------------
    wire io_local = ~io_addr[31];
    logic        l_we, l_re;
    logic [21:0] l_addr;
    logic [31:0] l_wdata;
    logic [3:0]  l_be;
    always_ff @(posedge clk) begin
        l_we    <= io_valid & io_local &  io_we & ~rst;
        l_re    <= io_valid & io_local & ~io_we & ~rst;
        l_addr  <= io_addr[21:0];
        l_wdata <= io_wdata;
        l_be    <= io_be;
    end
    wire sel_fb  = l_addr[21:20] == 2'd0;
    wire sel_pal = l_addr[21:20] == 2'd1;
    wire sel_reg = l_addr[21];

    logic        page_req, page_busy;
    logic [31:0] frames;
    video u_video (
        .clk, .rst,
        .fb_we({4{l_we & sel_fb}} & l_be), .fb_addr(l_addr[16:2]), .fb_wdata(l_wdata),
        .pal_we(l_we & sel_pal), .pal_addr(l_addr[9:2]), .pal_wdata(l_wdata[23:0]),
        .page_we(l_we & sel_reg & (l_addr[5:2] == 4'd0)), .page_wdata(l_wdata[0]),
        .page_req, .page_busy, .frames,
        .pclk, .prst, .vid_r, .vid_g, .vid_b, .vid_de, .vid_hs, .vid_vs);

    // ---- registers ---------------------------------------------------------
    // 00 page (w: page to show, r: {busy, page})   04 vblank count
    // 08 {sw, btn}                                  0C leds
    // 10/14 mtime in us                             18/1C mtimecmp
    // 20 CLK_HZ
    localparam [27:0] US_WRAP = CLK_HZ - 1_000_000;
    logic [27:0] us_acc;                // exact 1 MHz tick from any core clock
    (* ASYNC_REG = "TRUE" *) logic [7:0] gpio_s0;
    (* ASYNC_REG = "TRUE" *) logic [7:0] gpio_s1;
    logic        l_ack;
    logic [31:0] l_rdata;
    always_ff @(posedge clk) begin
        gpio_s0 <= {sw, btn};
        gpio_s1 <= gpio_s0;
        if (us_acc >= US_WRAP) begin
            us_acc <= us_acc - US_WRAP;
            mtime  <= mtime + 1'b1;
        end else us_acc <= us_acc + 28'd1_000_000;
        irq_timer <= mtime >= mtimecmp;

        l_ack <= l_re;
        case (l_addr[5:2])
            4'd0:    l_rdata <= {30'd0, page_busy, page_req};
            4'd1:    l_rdata <= frames;
            4'd2:    l_rdata <= {24'd0, gpio_s1};
            4'd3:    l_rdata <= {28'd0, led};
            4'd4:    l_rdata <= mtime[31:0];
            4'd5:    l_rdata <= mtime[63:32];
            4'd6:    l_rdata <= mtimecmp[31:0];
            4'd7:    l_rdata <= mtimecmp[63:32];
            4'd8:    l_rdata <= CLK_HZ;
            default: l_rdata <= 32'd0;
        endcase
        if (l_we & sel_reg) begin
            case (l_addr[5:2])
                4'd3: led             <= l_wdata[3:0];
                4'd6: mtimecmp[31:0]  <= l_wdata;
                4'd7: mtimecmp[63:32] <= l_wdata;
                default: ;
            endcase
        end
        if (rst) begin
            us_acc <= '0; mtime <= '0; mtimecmp <= '1; led <= '0; irq_timer <= 1'b0; l_ack <= 1'b0;
        end
    end

    // ---- bridge to the PS slave port: one outstanding single-beat access ----
    logic p_ack;
    logic [31:0] p_rdata_q;
    assign p_rready = 1'b1;
    assign p_bready = 1'b1;
    always_ff @(posedge clk) begin
        p_ack <= 1'b0;
        if (io_valid & ~io_local) begin
            p_addr    <= {io_addr[31:2], 2'b00};
            p_wdata   <= io_wdata;
            p_wstrb   <= io_be;
            p_arvalid <= ~io_we;
            p_awvalid <= io_we;
            p_wvalid  <= io_we;
        end else begin
            if (p_arready) p_arvalid <= 1'b0;
            if (p_awready) p_awvalid <= 1'b0;
            if (p_wready)  p_wvalid  <= 1'b0;
        end
        if (p_rvalid | p_bvalid) p_ack <= 1'b1;
        if (p_rvalid) p_rdata_q <= p_rdata;
        if (rst) begin
            p_arvalid <= 1'b0; p_awvalid <= 1'b0; p_wvalid <= 1'b0; p_ack <= 1'b0;
        end
    end

    assign io_ack   = l_ack | p_ack;
    assign io_rdata = l_ack ? l_rdata : p_rdata_q;
endmodule

`default_nettype wire

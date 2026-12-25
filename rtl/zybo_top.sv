// Zybo / Zybo Z7 top level.
//
// The Zynq PS is used as a memory controller and a UART. The RISC-V core reaches
// DDR through S_AXI_HP0 (data) and S_AXI_HP1 (instructions), and PS peripherals
// through S_AXI_GP0. The ARM only loads the program and then raises EMIO GPIO 0,
// which releases the RISC-V core from reset.
`default_nettype none

module zybo_top #(
    parameter int CPU_HZ = 100_000_000      // must match FCLK0 in vivado/build.tcl
) (
    inout  wire [14:0] DDR_addr,
    inout  wire [2:0]  DDR_ba,
    inout  wire        DDR_cas_n, DDR_ck_n, DDR_ck_p, DDR_cke, DDR_cs_n,
    inout  wire [3:0]  DDR_dm,
    inout  wire [31:0] DDR_dq,
    inout  wire [3:0]  DDR_dqs_n, DDR_dqs_p,
    inout  wire        DDR_odt, DDR_ras_n, DDR_reset_n, DDR_we_n,
    inout  wire        FIXED_IO_ddr_vrn, FIXED_IO_ddr_vrp,
    inout  wire [53:0] FIXED_IO_mio,
    inout  wire        FIXED_IO_ps_clk, FIXED_IO_ps_porb, FIXED_IO_ps_srstb,

    input  wire [3:0]  btn,
    input  wire [3:0]  sw,
    output wire [3:0]  led,
`ifdef ZYBO_V1
    output wire        hdmi_out_en,     // the original Zybo has a bidirectional HDMI port
`endif
    output wire        hdmi_clk_p, hdmi_clk_n,
    output wire [2:0]  hdmi_d_p, hdmi_d_n
);
    wire clk, fclk_vid, fclk_resetn, cpu_run;

    // ---- clocks: core clock is FCLK0. FCLK1 (100 MHz) feeds an MMCM for
    //      the 25 MHz pixel clock and its 5x serialiser clock
    wire clkfb, pclk_u, pclk_x5_u, pclk, pclk_x5, mmcm_locked;
    MMCME2_BASE #(
        .CLKIN1_PERIOD(10.0), .CLKFBOUT_MULT_F(10.0), .DIVCLK_DIVIDE(1),
        .CLKOUT0_DIVIDE_F(8.0), .CLKOUT1_DIVIDE(40)
    ) u_mmcm (
        .CLKIN1(fclk_vid), .CLKFBIN(clkfb), .CLKFBOUT(clkfb), .RST(~fclk_resetn), .PWRDWN(1'b0),
        .CLKOUT0(pclk_x5_u), .CLKOUT1(pclk_u), .LOCKED(mmcm_locked),
        .CLKOUT0B(), .CLKOUT1B(), .CLKOUT2(), .CLKOUT2B(), .CLKOUT3(), .CLKOUT3B(),
        .CLKOUT4(), .CLKOUT5(), .CLKOUT6(), .CLKFBOUTB());
    BUFG u_bufg_p  (.I(pclk_u),    .O(pclk));
    BUFG u_bufg_p5 (.I(pclk_x5_u), .O(pclk_x5));

    // ---- resets: asserted asynchronously, released synchronously
    (* ASYNC_REG = "TRUE" *) logic [3:0] rst_s = '1;
    (* ASYNC_REG = "TRUE" *) logic [3:0] prst_s = '1;
    wire arst  = ~(fclk_resetn & cpu_run & mmcm_locked);
    wire aprst = ~(fclk_resetn & mmcm_locked);
    always_ff @(posedge clk or posedge arst)
        if (arst) rst_s <= '1; else rst_s <= {rst_s[2:0], 1'b0};
    always_ff @(posedge pclk or posedge aprst)
        if (aprst) prst_s <= '1; else prst_s <= {prst_s[2:0], 1'b0};
    logic rst = 1'b1;
    always_ff @(posedge clk) rst <= rst_s[3];
    wire prst = prst_s[3];

    // ---- processor system on RISC-V
    wire        i_arvalid, i_arready, i_rvalid, i_rready, i_rlast;
    wire [31:0] i_araddr;
    wire [3:0]  i_arlen;
    wire [63:0] i_rdata;
    wire        d_arvalid, d_arready, d_rvalid, d_rready, d_rlast;
    wire        d_awvalid, d_awready, d_wvalid, d_wready, d_wlast, d_bvalid, d_bready;
    wire [31:0] d_araddr, d_awaddr;
    wire [3:0]  d_arlen, d_awlen;
    wire [63:0] d_rdata, d_wdata;
    wire        p_arvalid, p_arready, p_rvalid, p_rready;
    wire        p_awvalid, p_awready, p_wvalid, p_wready, p_bvalid, p_bready;
    wire [31:0] p_addr, p_rdata, p_wdata;
    wire [3:0]  p_wstrb;
    wire [7:0]  vid_r, vid_g, vid_b;
    wire        vid_de, vid_hs, vid_vs;

    soc #(.CLK_HZ(CPU_HZ)) u_soc (
        .clk, .rst, .pclk, .prst,
        .i_arvalid, .i_arready, .i_araddr, .i_arlen, .i_rvalid, .i_rready, .i_rdata, .i_rlast,
        .d_arvalid, .d_arready, .d_araddr, .d_arlen, .d_rvalid, .d_rready, .d_rdata, .d_rlast,
        .d_awvalid, .d_awready, .d_awaddr, .d_awlen, .d_wvalid, .d_wready, .d_wdata, .d_wlast,
        .d_bvalid, .d_bready,
        .p_arvalid, .p_arready, .p_addr, .p_rvalid, .p_rready, .p_rdata,
        .p_awvalid, .p_awready, .p_wvalid, .p_wready, .p_wdata, .p_wstrb, .p_bvalid, .p_bready,
        .btn, .sw, .led,
        .vid_r, .vid_g, .vid_b, .vid_de, .vid_hs, .vid_vs,
        .tr_valid(), .tr_pc(), .tr_we(), .tr_rd(), .tr_data(), .tr_trap());

    // ---- video out
    wire [9:0] t0, t1, t2;
    tmds_encoder u_t0 (.clk(pclk), .rst(prst), .d(vid_b), .c({vid_vs, vid_hs}), .de(vid_de), .q(t0));
    tmds_encoder u_t1 (.clk(pclk), .rst(prst), .d(vid_g), .c(2'b00),            .de(vid_de), .q(t1));
    tmds_encoder u_t2 (.clk(pclk), .rst(prst), .d(vid_r), .c(2'b00),            .de(vid_de), .q(t2));
    tmds_serializer u_s0 (.pclk, .pclk_x5, .rst(prst), .d(t0), .p(hdmi_d_p[0]), .n(hdmi_d_n[0]));
    tmds_serializer u_s1 (.pclk, .pclk_x5, .rst(prst), .d(t1), .p(hdmi_d_p[1]), .n(hdmi_d_n[1]));
    tmds_serializer u_s2 (.pclk, .pclk_x5, .rst(prst), .d(t2), .p(hdmi_d_p[2]), .n(hdmi_d_n[2]));
    tmds_serializer u_sc (.pclk, .pclk_x5, .rst(prst), .d(10'b0000011111), .p(hdmi_clk_p), .n(hdmi_clk_n));
`ifdef ZYBO_V1
    assign hdmi_out_en = 1'b1;
`endif

    // ---- Zynq PS (block design built by vivado/build.tcl)
    zynq_ps_wrapper u_ps (
        .DDR_addr, .DDR_ba, .DDR_cas_n, .DDR_ck_n, .DDR_ck_p, .DDR_cke, .DDR_cs_n, .DDR_dm,
        .DDR_dq, .DDR_dqs_n, .DDR_dqs_p, .DDR_odt, .DDR_ras_n, .DDR_reset_n, .DDR_we_n,
        .FIXED_IO_ddr_vrn, .FIXED_IO_ddr_vrp, .FIXED_IO_mio, .FIXED_IO_ps_clk,
        .FIXED_IO_ps_porb, .FIXED_IO_ps_srstb,
        .FCLK_CLK0(clk), .FCLK_CLK1(fclk_vid), .FCLK_RESET0_N(fclk_resetn), .cpu_run(cpu_run),

        .S_AXI_HP0_arid(6'd0), .S_AXI_HP0_araddr(d_araddr), .S_AXI_HP0_arlen(d_arlen),
        .S_AXI_HP0_arsize(3'd3), .S_AXI_HP0_arburst(2'b01), .S_AXI_HP0_arlock(2'b00),
        .S_AXI_HP0_arcache(4'b0011), .S_AXI_HP0_arprot(3'b000), .S_AXI_HP0_arqos(4'd0),
        .S_AXI_HP0_arvalid(d_arvalid), .S_AXI_HP0_arready(d_arready),
        .S_AXI_HP0_rid(), .S_AXI_HP0_rdata(d_rdata), .S_AXI_HP0_rresp(), .S_AXI_HP0_rlast(d_rlast),
        .S_AXI_HP0_rvalid(d_rvalid), .S_AXI_HP0_rready(d_rready),
        .S_AXI_HP0_awid(6'd0), .S_AXI_HP0_awaddr(d_awaddr), .S_AXI_HP0_awlen(d_awlen),
        .S_AXI_HP0_awsize(3'd3), .S_AXI_HP0_awburst(2'b01), .S_AXI_HP0_awlock(2'b00),
        .S_AXI_HP0_awcache(4'b0011), .S_AXI_HP0_awprot(3'b000), .S_AXI_HP0_awqos(4'd0),
        .S_AXI_HP0_awvalid(d_awvalid), .S_AXI_HP0_awready(d_awready),
        .S_AXI_HP0_wid(6'd0), .S_AXI_HP0_wdata(d_wdata), .S_AXI_HP0_wstrb(8'hFF),
        .S_AXI_HP0_wlast(d_wlast), .S_AXI_HP0_wvalid(d_wvalid), .S_AXI_HP0_wready(d_wready),
        .S_AXI_HP0_bid(), .S_AXI_HP0_bresp(), .S_AXI_HP0_bvalid(d_bvalid), .S_AXI_HP0_bready(d_bready),

        .S_AXI_HP1_arid(6'd0), .S_AXI_HP1_araddr(i_araddr), .S_AXI_HP1_arlen(i_arlen),
        .S_AXI_HP1_arsize(3'd3), .S_AXI_HP1_arburst(2'b01), .S_AXI_HP1_arlock(2'b00),
        .S_AXI_HP1_arcache(4'b0011), .S_AXI_HP1_arprot(3'b000), .S_AXI_HP1_arqos(4'd0),
        .S_AXI_HP1_arvalid(i_arvalid), .S_AXI_HP1_arready(i_arready),
        .S_AXI_HP1_rid(), .S_AXI_HP1_rdata(i_rdata), .S_AXI_HP1_rresp(), .S_AXI_HP1_rlast(i_rlast),
        .S_AXI_HP1_rvalid(i_rvalid), .S_AXI_HP1_rready(i_rready),
        .S_AXI_HP1_awid(6'd0), .S_AXI_HP1_awaddr(32'd0), .S_AXI_HP1_awlen(4'd0),
        .S_AXI_HP1_awsize(3'd3), .S_AXI_HP1_awburst(2'b01), .S_AXI_HP1_awlock(2'b00),
        .S_AXI_HP1_awcache(4'b0000), .S_AXI_HP1_awprot(3'b000), .S_AXI_HP1_awqos(4'd0),
        .S_AXI_HP1_awvalid(1'b0), .S_AXI_HP1_awready(),
        .S_AXI_HP1_wid(6'd0), .S_AXI_HP1_wdata(64'd0), .S_AXI_HP1_wstrb(8'h00),
        .S_AXI_HP1_wlast(1'b0), .S_AXI_HP1_wvalid(1'b0), .S_AXI_HP1_wready(),
        .S_AXI_HP1_bid(), .S_AXI_HP1_bresp(), .S_AXI_HP1_bvalid(), .S_AXI_HP1_bready(1'b1),

        .S_AXI_GP0_arid(6'd0), .S_AXI_GP0_araddr(p_addr), .S_AXI_GP0_arlen(4'd0),
        .S_AXI_GP0_arsize(3'd2), .S_AXI_GP0_arburst(2'b01), .S_AXI_GP0_arlock(2'b00),
        .S_AXI_GP0_arcache(4'b0000), .S_AXI_GP0_arprot(3'b000), .S_AXI_GP0_arqos(4'd0),
        .S_AXI_GP0_arvalid(p_arvalid), .S_AXI_GP0_arready(p_arready),
        .S_AXI_GP0_rid(), .S_AXI_GP0_rdata(p_rdata), .S_AXI_GP0_rresp(), .S_AXI_GP0_rlast(),
        .S_AXI_GP0_rvalid(p_rvalid), .S_AXI_GP0_rready(p_rready),
        .S_AXI_GP0_awid(6'd0), .S_AXI_GP0_awaddr(p_addr), .S_AXI_GP0_awlen(4'd0),
        .S_AXI_GP0_awsize(3'd2), .S_AXI_GP0_awburst(2'b01), .S_AXI_GP0_awlock(2'b00),
        .S_AXI_GP0_awcache(4'b0000), .S_AXI_GP0_awprot(3'b000), .S_AXI_GP0_awqos(4'd0),
        .S_AXI_GP0_awvalid(p_awvalid), .S_AXI_GP0_awready(p_awready),
        .S_AXI_GP0_wid(6'd0), .S_AXI_GP0_wdata(p_wdata), .S_AXI_GP0_wstrb(p_wstrb),
        .S_AXI_GP0_wlast(1'b1), .S_AXI_GP0_wvalid(p_wvalid), .S_AXI_GP0_wready(p_wready),
        .S_AXI_GP0_bid(), .S_AXI_GP0_bresp(), .S_AXI_GP0_bvalid(p_bvalid), .S_AXI_GP0_bready(p_bready));
endmodule

`default_nettype wire

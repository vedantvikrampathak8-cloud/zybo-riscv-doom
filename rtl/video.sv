// 640x480@60 scan-out of a double-buffered 320x200x8 framebuffer with palette.
// 2x horizontally, 2.4x vertically (12 output lines per 5 source lines), which
// is the 4:3 picture the game was drawn for.
`default_nettype none

module video (
    // CPU side
    input  wire         clk,
    input  wire         rst,
    input  wire  [3:0]  fb_we,
    input  wire  [14:0] fb_addr,        // word address, bit 14 = page
    input  wire  [31:0] fb_wdata,
    input  wire         pal_we,
    input  wire  [7:0]  pal_addr,
    input  wire  [23:0] pal_wdata,      // RRGGBB
    input  wire         page_we,
    input  wire         page_wdata,
    output logic        page_req,
    output logic        page_busy,      // flip requested, not on screen yet
    output logic [31:0] frames,         // vblank counter

    // pixel side
    input  wire         pclk,
    input  wire         prst,
    output logic [7:0]  vid_r, vid_g, vid_b,
    output logic        vid_de, vid_hs, vid_vs
);
    localparam int H_ACT = 640, H_FP = 16, H_SYNC = 96, H_TOT = 800;
    localparam int V_ACT = 480, V_FP = 10, V_SYNC = 2,  V_TOT = 525;

    // ---- memories: 2 pages x 16K words, dual clock -----------------------
    (* ram_style = "block" *) logic [31:0] fb [0:32767];
    always_ff @(posedge clk) begin
        if (fb_we[0]) fb[fb_addr][ 7: 0] <= fb_wdata[ 7: 0];
        if (fb_we[1]) fb[fb_addr][15: 8] <= fb_wdata[15: 8];
        if (fb_we[2]) fb[fb_addr][23:16] <= fb_wdata[23:16];
        if (fb_we[3]) fb[fb_addr][31:24] <= fb_wdata[31:24];
    end
    (* ram_style = "block" *) logic [23:0] pal [0:255];
    always_ff @(posedge clk) if (pal_we) pal[pal_addr] <= pal_wdata;

    // ---- page flip handshake --------------------------------------------
    logic page_cur;                                     // pclk domain
    (* ASYNC_REG = "TRUE" *) logic [1:0] req_s;
    (* ASYNC_REG = "TRUE" *) logic [1:0] cur_s;
    (* ASYNC_REG = "TRUE" *) logic [2:0] vbl_s;
    logic vblank;
    always_ff @(posedge clk) begin
        if (page_we) page_req <= page_wdata;
        cur_s <= {cur_s[0], page_cur};
        vbl_s <= {vbl_s[1:0], vblank};
        if (vbl_s[1] & ~vbl_s[2]) frames <= frames + 1'b1;
        if (rst) begin page_req <= 1'b0; frames <= '0; end
    end
    assign page_busy = page_req != cur_s[1];

    // ---- timing ----------------------------------------------------------
    logic [9:0]  h, v;
    logic [13:0] row;                                   // first word of source line
    logic [3:0]  dda;
    always_ff @(posedge pclk) begin
        req_s <= {req_s[0], page_req};
        if (h == H_TOT - 1) begin
            h <= '0;
            v <= (v == V_TOT - 1) ? 10'd0 : v + 1'b1;
            if (v == V_TOT - 1) begin
                row <= '0; dda <= '0;
            end else if (v < V_ACT - 1) begin
                if (dda >= 4'd7) begin dda <= dda - 4'd7; row <= row + 14'd80; end
                else             dda <= dda + 4'd5;
            end
            vblank <= (v >= V_ACT - 1) & (v != V_TOT - 1);
            if (v == V_ACT - 1) page_cur <= req_s[1];   // flip only while blanked
        end else h <= h + 1'b1;
        if (prst) begin
            h <= '0; v <= '0; row <= '0; dda <= '0; page_cur <= 1'b0; vblank <= 1'b0;
        end
    end

    // ---- pixel pipeline: address -> word -> index -> colour ---------------
    wire [14:0] rd_addr = {page_cur, row + {7'd0, h[9:3]}};
    logic [31:0] word_q;
    logic [1:0]  sel_q;
    logic [23:0] rgb_q;
    logic [2:0]  de_d, hs_d, vs_d;
    wire  [7:0]  index = word_q[8*sel_q +: 8];
    always_ff @(posedge pclk) begin
        word_q <= fb[rd_addr];
        sel_q  <= h[2:1];
        rgb_q  <= pal[index];
        de_d   <= {de_d[1:0], (h < H_ACT) & (v < V_ACT)};
        hs_d   <= {hs_d[1:0], ~((h >= H_ACT + H_FP) & (h < H_ACT + H_FP + H_SYNC))};
        vs_d   <= {vs_d[1:0], ~((v >= V_ACT + V_FP) & (v < V_ACT + V_FP + V_SYNC))};
        {vid_r, vid_g, vid_b} <= de_d[1] ? rgb_q : 24'd0;
        if (prst) de_d <= '0;
    end
    assign vid_de = de_d[2];
    assign vid_hs = hs_d[2];
    assign vid_vs = vs_d[2];
endmodule

`default_nettype wire

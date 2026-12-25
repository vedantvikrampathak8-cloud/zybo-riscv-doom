// DVI over the HDMI connector: TMDS encode in the pixel clock, 10:1 DDR
// serialisers at 5x. DVI has no audio, which this design does not have either.
`default_nettype none

module tmds_encoder (
    input  wire        clk,
    input  wire        rst,
    input  wire  [7:0] d,
    input  wire  [1:0] c,       // control bits, sent while de is low
    input  wire        de,
    output logic [9:0] q
);
    // stage 1: transition minimised word
    logic [8:0] qm, qm_r;
    logic [3:0] n1d;
    logic [1:0] c_r;
    logic       de_r;
    always_comb begin
        n1d = 4'd0;
        for (int i = 0; i < 8; i++) n1d = n1d + {3'd0, d[i]};
        qm[0] = d[0];
        for (int i = 1; i < 8; i++)
            qm[i] = qm[i-1] ^ d[i] ^ ((n1d > 4'd4) | (n1d == 4'd4 & ~d[0]));
        qm[8] = ~((n1d > 4'd4) | (n1d == 4'd4 & ~d[0]));
    end
    always_ff @(posedge clk) begin
        qm_r <= qm; c_r <= c; de_r <= de;
        if (rst) de_r <= 1'b0;
    end

    // stage 2: DC balance
    logic signed [4:0] disp, diff;      // diff = ones - zeros in qm_r[7:0], halved
    always_comb begin
        diff = -5'sd4;
        for (int i = 0; i < 8; i++) diff = diff + $signed({4'd0, qm_r[i]});
    end
    always_ff @(posedge clk) begin
        if (!de_r) begin
            disp <= '0;
            case (c_r)
                2'b00:   q <= 10'b1101010100;
                2'b01:   q <= 10'b0010101011;
                2'b10:   q <= 10'b0101010100;
                default: q <= 10'b1010101011;
            endcase
        end else if (disp == 0 || diff == 0) begin
            q    <= {~qm_r[8], qm_r[8], qm_r[8] ? qm_r[7:0] : ~qm_r[7:0]};
            disp <= qm_r[8] ? disp + diff : disp - diff;
        end else if (disp[4] == diff[4]) begin
            q    <= {1'b1, qm_r[8], ~qm_r[7:0]};
            disp <= disp - diff + $signed({4'd0, qm_r[8]});
        end else begin
            q    <= {1'b0, qm_r[8], qm_r[7:0]};
            disp <= disp + diff - $signed({4'd0, ~qm_r[8]});
        end
        if (rst) disp <= '0;
    end
endmodule

module tmds_serializer (
    input  wire       pclk,
    input  wire       pclk_x5,
    input  wire       rst,
    input  wire [9:0] d,
    output wire       p, n
);
    wire s1, s2, o;
    OSERDESE2 #(
        .DATA_RATE_OQ("DDR"), .DATA_RATE_TQ("SDR"), .DATA_WIDTH(10),
        .SERDES_MODE("MASTER"), .TRISTATE_WIDTH(1)
    ) u_m (
        .OQ(o), .OFB(), .TQ(), .TFB(), .TBYTEOUT(), .SHIFTOUT1(), .SHIFTOUT2(),
        .CLK(pclk_x5), .CLKDIV(pclk), .RST(rst), .OCE(1'b1), .TCE(1'b0), .TBYTEIN(1'b0),
        .D1(d[0]), .D2(d[1]), .D3(d[2]), .D4(d[3]), .D5(d[4]), .D6(d[5]), .D7(d[6]), .D8(d[7]),
        .T1(1'b0), .T2(1'b0), .T3(1'b0), .T4(1'b0), .SHIFTIN1(s1), .SHIFTIN2(s2));
    OSERDESE2 #(
        .DATA_RATE_OQ("DDR"), .DATA_RATE_TQ("SDR"), .DATA_WIDTH(10),
        .SERDES_MODE("SLAVE"), .TRISTATE_WIDTH(1)
    ) u_s (
        .OQ(), .OFB(), .TQ(), .TFB(), .TBYTEOUT(), .SHIFTOUT1(s1), .SHIFTOUT2(s2),
        .CLK(pclk_x5), .CLKDIV(pclk), .RST(rst), .OCE(1'b1), .TCE(1'b0), .TBYTEIN(1'b0),
        .D1(1'b0), .D2(1'b0), .D3(d[8]), .D4(d[9]), .D5(1'b0), .D6(1'b0), .D7(1'b0), .D8(1'b0),
        .T1(1'b0), .T2(1'b0), .T3(1'b0), .T4(1'b0), .SHIFTIN1(1'b0), .SHIFTIN2(1'b0));
    OBUFDS #(.IOSTANDARD("TMDS_33")) u_ob (.I(o), .O(p), .OB(n));
endmodule

`default_nettype wire

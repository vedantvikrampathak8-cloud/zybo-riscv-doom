// Inference templates: one write port, one registered read port, same clock.
// Same-address read-during-write returns OLD data; the caches bypass around it.
`default_nettype none

module ram_sdp #(
    parameter int W  = 32,
    parameter int AW = 9
) (
    input  wire          clk,
    input  wire          we,
    input  wire [AW-1:0] waddr,
    input  wire [W-1:0]  wdata,
    input  wire          re,
    input  wire [AW-1:0] raddr,
    output logic [W-1:0] rdata
);
    (* ram_style = "block" *) logic [W-1:0] mem [0:(1<<AW)-1];
    initial for (int i = 0; i < (1<<AW); i++) mem[i] = '0;
    always @(posedge clk) if (we) mem[waddr] <= wdata;
    always_ff @(posedge clk) if (re) rdata <= mem[raddr];
endmodule

// 32-bit wide with byte write enables
module ram_sdp_be #(
    parameter int AW = 10
) (
    input  wire          clk,
    input  wire [3:0]    we,
    input  wire [AW-1:0] waddr,
    input  wire [31:0]   wdata,
    input  wire          re,
    input  wire [AW-1:0] raddr,
    output logic [31:0]  rdata
);
    (* ram_style = "block" *) logic [31:0] mem [0:(1<<AW)-1];
    always @(posedge clk) begin
        if (we[0]) mem[waddr][ 7: 0] <= wdata[ 7: 0];
        if (we[1]) mem[waddr][15: 8] <= wdata[15: 8];
        if (we[2]) mem[waddr][23:16] <= wdata[23:16];
        if (we[3]) mem[waddr][31:24] <= wdata[31:24];
    end
    always_ff @(posedge clk) if (re) rdata <= mem[raddr];
endmodule

`default_nettype wire

// Encodes random pixels, decodes them the way a monitor does, checks DC balance.
module tb_tmds;
    logic clk = 0, rst = 1, de = 0; logic [7:0] d = 0; logic [1:0] c = 0; logic [9:0] q;
    tmds_encoder dut (.*);
    logic [7:0] dq [0:2]; logic [1:0] cq [0:2]; logic [2:0] eq = 0;
    int errs = 0, n = 0, bal = 0, maxbal = 0;
    always #5 clk = ~clk;
    function automatic logic [7:0] dec(input logic [9:0] w);
        logic [7:0] m; m = w[9] ? ~w[7:0] : w[7:0]; dec[0] = m[0];
        for (int i = 1; i < 8; i++) dec[i] = w[8] ? m[i] ^ m[i-1] : ~(m[i] ^ m[i-1]);
    endfunction
    initial begin
        repeat (4) @(negedge clk); rst = 0;
        for (int i = 0; i < 400000; i++) begin
            @(negedge clk);
            // q now reflects what was driven two edges ago
            if (i > 3) begin
                if (eq[1]) begin
                    n++; if (dec(q) !== dq[1]) errs++;
                    for (int k = 0; k < 10; k++) bal += q[k] ? 1 : -1;
                    if (bal > maxbal) maxbal = bal; if (-bal > maxbal) maxbal = -bal;
                end else begin
                    bal = 0;
                    if (q !== (cq[1] == 0 ? 10'h354 : cq[1] == 1 ? 10'h0AB : cq[1] == 2 ? 10'h154 : 10'h2AB)) errs++;
                end
            end
            dq[1] = dq[0]; cq[1] = cq[0]; eq[1] = eq[0];
            d = (i / 5000) % 3 == 0 ? $urandom : (i / 5000) % 3 == 1 ? {8{i[3]}} : i[7:0]; c = $urandom; de = (i % 800) < 640;
            dq[0] = d; cq[0] = c; eq[0] = de;
        end
        $display("tmds: %0d pixels, %0d errors, worst running disparity %0d", n, errs, maxbal);
        $finish;
    end
endmodule

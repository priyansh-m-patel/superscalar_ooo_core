module cov;
    bit a, b;
    covergroup cg;
        aa: coverpoint a;
        bb: coverpoint b;
        both: cross aa, bb;
    endgroup
    cg g = new;
    initial begin
        for (int i=0; i<4; i++) begin
            {a,b} = i;
            g.sample();
        end
        if (g.get_inst_coverage()!=100) $fatal(1,"missing cross bins");
        $display("COV_PASS");
        $finish;
    end
endmodule

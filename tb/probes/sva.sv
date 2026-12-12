module sva;
    bit clk, req, ack;
    always #1 clk = !clk;
    assert property (@(posedge clk) req |=> ack) else $fatal(1,"SVA_TRIP");
    initial begin
        #2;
        req=1;
        #2;
        req=0;
        ack=!$test$plusargs("BAD");
        #4;
        $display("SVA_PASS");
        $finish;
    end
endmodule

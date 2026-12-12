module rnd;
    class Transaction;
        rand int v;
        constraint valid {v inside {[1:3]};}
    endclass
    initial begin
        Transaction t = new;
        repeat(8)
            if (!t.randomize() || !(t.v inside {[1:3]})) $fatal(1,"random constraint");
        if (t.randomize() with {v==4;}) $fatal(1,"inconsistent constraints accepted");
        $display("RND_PASS");
        $finish;
    end
endmodule

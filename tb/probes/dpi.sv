module dpi;
    import "DPI-C" function int plusone(input int x);
    initial begin
        if (plusone(41)!=42) $fatal(1,"DPI return value");
        $display("DPI_PASS");
        $finish;
    end
endmodule

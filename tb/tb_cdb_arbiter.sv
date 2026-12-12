`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_cdb_arbiter;
    logic clk = 0, reset = 1, flush = 0;
    logic [3:0] request = 15;
    logic [39:0] packet [4];
    wire [3:0] grant, narrow_grant;
    wire [39:0] broadcast [4], narrow [2];
    wire [4:0] five_grant;
    wire [39:0] five_packets [5], five_results [4];
    for (genvar s=0;s<5;s++) assign five_packets[s]={`CDB_NORMAL,6'(s),32'(s)};
    cdb_arbiter #(.SOURCES(5),.LANES(4)) five_to_four (
        .clk,.reset,.flush,.request(5'b11111),.packet(five_packets),
        .grant(five_grant),.broadcast(five_results));
    always #5 clk = ~clk;
    cdb_arbiter direct (.*);
    cdb_arbiter #(.LANES(2)) shared (.clk, .reset, .flush, .request, .packet,
        .grant(narrow_grant), .broadcast(narrow));

    initial begin
        packet[0] = {`CDB_NORMAL, 6'd0, 32'd0};
        packet[1] = {`CDB_NORMAL, 6'd63, 32'd1};
        packet[2] = {`CDB_STORE_ADDR, 6'd2, 32'd4};
        packet[3] = {`CDB_STORE_DATA, 6'd2, 32'd0};
        @(negedge clk);
        if (grant !== 0 || narrow_grant !== 0) $fatal(1, "Grant during reset");
        reset = 0;
        for (int mask = 0; mask < 16; mask++) begin
            request = mask;
            #1;
            if (grant !== request) $fatal(1, "Direct grants");
            if (mask == 1 && broadcast[0] !== 0) $fatal(1, "Packet leaked before the clock edge");
            if ((narrow_grant & ~request) != 0 ||
                $countones(narrow_grant) != ($countones(request) > 2 ? 2 : $countones(request)))
                $fatal(1, "Incorrect shared grants");
            @(negedge clk);
            foreach (packet[i])
                if (broadcast[i] !== (request[i] ? packet[i] : 40'b0)) $fatal(1, "Packet mismatch");
        end
        flush = 1;
        #1;
        if (grant !== 0 || narrow_grant !== 0 || narrow[0] !== 0 || narrow[1] !== 0)
            $fatal(1, "Flush leaked a packet");
        @(negedge clk);
        flush = 0;
        #1;
        if (narrow[0] !== 0 || narrow[1] !== 0) $fatal(1, "Flushed packet remained registered");
        for (int cycle = 0; cycle < 8; cycle++) begin
            #1;
            if (narrow_grant !== (cycle % 2 ? 4'b1100 : 4'b0011)) $fatal(1, "Unfair grants");
            if (five_grant !== ~(5'b1 << ((4*cycle+4)%5))) $fatal(1,"5:4 grant rotation");
            @(negedge clk);
            foreach (five_results[i])
                if (five_results[i] !== five_packets[(4*cycle+i)%5]) $fatal(1,"5:4 broadcast order");
            foreach (narrow[i])
                if (narrow[i] !== packet[2*(cycle%2)+i]) $fatal(1, "Wrong shared packet");
        end
        $display("PASS tb_cdb_arbiter");
        $finish;
    end
endmodule

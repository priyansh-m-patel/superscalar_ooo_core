`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_fetch_unit;
    logic clk = 0, reset = 1;
    always #5 clk = ~clk;
    task automatic tick;
        @(posedge clk); #1;
    endtask
    initial #10000 $fatal(1, "Timeout");

    logic stall = 0, redirect_valid = 0;
    logic [31:0] redirect_pc = 0;
    wire [31:0] fetch_pc [4], fetch_instr [4];
    wire fetch_valid [4];
    fetch_unit dut (.*);

    task automatic check_bundle(input int unsigned base);
        for (int i = 0; i < 4; i++) begin
            int unsigned word_idx;
            logic valid_lane;
            word_idx = base / 4 + i;
            valid_lane = !reset && word_idx < 1024;
            if (fetch_pc[i] !== base + 4*i || fetch_valid[i] !== valid_lane ||
                fetch_instr[i] !== (valid_lane ? 32'h80000000 + word_idx : `OPC_NOP))
                $fatal(1, "Fetch mismatch at base %h lane %0d", base, i);
        end
    endtask

    initial begin
        foreach (dut.imem[i]) dut.imem[i] = 32'h80000000 + i;
        tick(); check_bundle(0);
        reset = 0;
        #1; check_bundle(0);
        tick(); check_bundle(16);
        stall = 1;
        repeat (3) begin tick(); check_bundle(16); end
        redirect_valid = 1;
        redirect_pc = 12;
        tick(); check_bundle(12);
        redirect_valid = 0;
        stall = 0;
        tick(); check_bundle(28);
        redirect_valid = 1;
        redirect_pc = 4088;
        tick(); check_bundle(4088);
        redirect_valid = 0;
        tick(); check_bundle(4104);
        reset = 1;
        redirect_valid = 1;
        tick(); check_bundle(0);
        $display("PASS tb_fetch_unit");
        $finish;
    end
endmodule

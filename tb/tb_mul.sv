`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_mul;
    logic clk = 0;
    logic [31:0] A, B, Y;
    logic [3:0] opcode;
    logic [31:0] expected[$];
    logic reset = 1, flush = 0, in_valid = 1, out_ready = 1;
    logic [5:0] in_tag = 0, out_tag;
    logic in_ready, out_valid;
    mul dut (.*);
    always #5 clk = ~clk;

    task automatic send(input logic [3:0] op, input logic [31:0] a, b, result);
        logic [31:0] due;
        @(negedge clk);
        reset = 0;
        opcode = op;
        A = a;
        B = b;
        expected.push_back(result);
        @(posedge clk);
        #1;
        if (expected.size() == 3) begin
            due = expected.pop_front();
            if (Y !== due) $fatal(1, "Expected %h on third edge, got %h", due, Y);
        end
    endtask

    initial begin
        send(`ALU_MUL,    32'd7,        32'd9,        32'd63);
        send(`ALU_MULH,   32'h80000000, 32'hffffffff, 32'h00000000);
        send(`ALU_MULHSU, 32'h80000000, 32'hffffffff, 32'h80000000);
        send(`ALU_MULHU,  32'h80000000, 32'hffffffff, 32'h7fffffff);
        send(`ALU_MULH,   32'hffffffff, 32'd2,        32'hffffffff);
        send(`ALU_ADD,    32'd2,        32'd3,        32'd0);
        send(`ALU_MUL,    32'hffffffff, 32'hffffffff, 32'd1);
        repeat (2) send(`ALU_ADD, 0, 0, 0); // Drain the final two results.
        $display("PASS tb_mul");
        $finish;
    end
endmodule

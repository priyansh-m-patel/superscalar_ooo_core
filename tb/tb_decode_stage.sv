`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_decode_stage;
    logic clk = 0, reset = 1, flush = 0, stall = 0;
    always #5 clk = ~clk;
    logic [31:0] fetch_pc [4], fetch_instr [4];
    logic fetch_valid [4];
    wire [`UOP_W-1:0] uop_bundle [4];
    decode_stage dut (.*);

    // Flags in order: writes rd, uses rs2, store, load, control flow.
    task automatic check_lane(input int i, input logic [31:0] imm,
                              input logic [2:0] fu, input logic [3:0] op,
                              input logic [4:0] flags);
        logic [31:0] ins;
        logic [`UOP_W-1:0] expected;
        ins = fetch_instr[i];
        expected = {20'b0, flags, op, fu, imm, ins[11:7], ins[24:20],
                    ins[19:15], ins, fetch_pc[i], fetch_valid[i]};
        if (uop_bundle[i] !== expected)
            $fatal(1, "Decode %h lane %0d got %h expected %h", ins, i, uop_bundle[i], expected);
    endtask

    initial begin
        foreach (fetch_pc[i]) begin
            fetch_pc[i] = 32'h400 + 4*i;
            fetch_valid[i] = 1;
        end
        fetch_instr[0] = 32'hff908193; // addi x3,x1,-7
        fetch_instr[1] = 32'h402081b3; // sub
        fetch_instr[2] = 32'h022081b3; // mul
        fetch_instr[3] = `OPC_NOP;
        @(negedge clk);
        foreach (uop_bundle[i])
            if (uop_bundle[i] !== '0) $fatal(1, "Reset left a decoded uop");
        reset = 0;
        @(negedge clk);
        check_lane(0, -7, `FU_ALU, `ALU_ADD, 5'b10000);
        check_lane(1, 0, `FU_ALU, `ALU_SUB, 5'b11000);
        check_lane(2, 0, `FU_MUL, `ALU_MUL, 5'b11000);
        check_lane(3, 0, `FU_ALU, `ALU_ADD, 0);

        fetch_instr[0] = 32'habcde337;
        fetch_instr[1] = 32'h80000397;
        fetch_instr[2] = 32'hffc0a283; // lw x5,-4(x1)
        fetch_instr[3] = 32'hfe209f23; // sh x2,-2(x1)
        @(negedge clk);
        check_lane(0, 32'habcde000, `FU_ALU, `ALU_LUI, 5'b10000);
        check_lane(1, 32'h80000000, `FU_ALU, `ALU_AUIPC, 5'b10000);
        check_lane(2, -4, `FU_LSU, `LSU_LW, 5'b10010);
        check_lane(3, -2, `FU_LSU, `LSU_SH, 5'b01100);

        // Decode only. No branch execution hardware is required.
        stall = 1;
        fetch_instr[0] = 32'hfe208ee3; // beq x1,x2,-4
        fetch_instr[1] = 32'h008000ef; // jal x1,8
        fetch_instr[2] = 32'h00408067; // jalr x0,4(x1)
        fetch_valid[3] = 0;
        begin
            logic [`UOP_W-1:0] held;
            held = uop_bundle[0];
            @(negedge clk);
            if (uop_bundle[0] !== held) $fatal(1, "Stall overwrote decoded uop");
        end
        stall = 0;
        @(negedge clk);
        check_lane(0, -4, `FU_ALU, `ALU_SUB, 5'b01001);
        check_lane(1, 8, `FU_ALU, `ALU_ADD, 5'b10001);
        check_lane(2, 4, `FU_ALU, `ALU_ADD, 5'b00001);
        check_lane(3, -2, `FU_LSU, `LSU_SH, 5'b01100);
        stall = 1;
        flush = 1;
        @(negedge clk);
        foreach (uop_bundle[i])
            if (uop_bundle[i] !== '0) $fatal(1, "Flush left a decoded uop");
        $display("PASS tb_decode_stage");
        $finish;
    end
endmodule

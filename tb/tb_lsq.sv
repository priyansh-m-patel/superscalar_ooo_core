`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_lsq;
    logic clk = 0, reset = 1, flush, dispatch_fire = 0, cdb_ready = 0;
    logic [5:0] rob_head;
    logic [143:0] uops_in [4];
    logic [88:0] issue_lsu [2];
    logic dispatch_ready, read_valid;
    logic [1:0] issue_fault;
    logic [31:0] read_addr, read_word;
    logic [39:0] cdb_out;
    logic [3:0] retire_valid, mem_we;
    logic [5:0] retire_tag [4];
    logic [31:0] mem_w_addr [4], mem_w_data [4];
    logic [3:0] mem_w_mask [4];
    int reads = 0, writes = 0;
    lsq #(.MEM_DEPTH(16)) dut (.*);
    logic branch_valid = 0;
    logic [5:0] branch_tag;
    logic [31:0] branch_next_pc;
    logic [39:0] CDB_in [4], control_result = 0;
    assign CDB_in[0] = cdb_ready ? cdb_out : '0;
    assign CDB_in[1] = control_result;
    assign CDB_in[2] = 0;
    assign CDB_in[3] = 0;
    wire [5:0] fault_tag [2];
    for (genvar f = 0; f < 2; f++) assign fault_tag[f] = issue_lsu[f][87:82];
    rob retirement (.issue_fault, .fault_tag, .fault_stop(), .fault_pc(), .fault_cause(),
        .clk, .reset, .dispatch_fire, .uops_in, .CDB_in,
        .branch_valid, .branch_tag, .branch_next_pc,
        .head_out(rob_head), .retire_valid, .retire_tag, .mem_we, .mem_w_addr,
        .mem_w_data, .mem_w_mask, .redirect_valid(flush),
        .retire_we(), .retire_rd(), .retire_data(), .redirect_pc(), .stall());
    mem #(.MEM_DEPTH(16)) memory (
        .clk, .reset, .read_valid, .read_addr, .read_word,
        .mem_we, .mem_w_addr, .mem_w_data, .mem_w_mask
    );
    always #5 clk = ~clk;
    always @(posedge clk) begin
        if (read_valid) reads++;
        for (int r = 0; r < 4; r++)
            if (mem_we[r]) writes++;
    end

    task automatic tick;
        @(negedge clk);
    endtask

    task automatic reserve(input int lane, input logic [5:0] tag,
                           input logic [3:0] op, input int imm);
        uops_in[lane] = '0;
        uops_in[lane][`UOP_VALID] = 1;
        uops_in[lane][`UOP_ROB_TAG] = tag;
        uops_in[lane][`UOP_IS_STORE] = op >= `LSU_SB;
        uops_in[lane][`UOP_IS_LOAD] = op < `LSU_SB;
        uops_in[lane][`UOP_ALU_OP] = op;
        uops_in[lane][`UOP_IMM] = imm;
    endtask

    task automatic dispatch;
        dispatch_fire = 1;
        #1;
        if (dispatch_ready !== 1) $fatal(1, "Unexpected dispatch stall");
        tick();
        dispatch_fire = 0;
        foreach (uops_in[i]) uops_in[i] = 0;
    endtask

    task automatic issue(input int lane, input logic [5:0] tag, input int base, data);
        issue_lsu[lane] = {1'b1, tag, 4'b0, 1'b1, 6'b0, base, 1'b1, 6'b0, data};
    endtask

    task automatic expect_message(input logic [1:0] kind, input logic [5:0] tag,
                                  input logic [31:0] value);
        repeat (12) begin
            #1;
            if (cdb_out[39:38] != 0) begin
                if (cdb_out !== {kind, tag, value}) $fatal(1, "Unexpected CDB %h", cdb_out);
                cdb_ready = 1;
                tick();
                cdb_ready = 0;
                return;
            end
            tick();
        end
        $fatal(1, "Timeout waiting for tag %d", tag);
    endtask

    initial begin
        foreach (uops_in[i]) uops_in[i] = 0;
        foreach (issue_lsu[i]) issue_lsu[i] = 0;
        tick();
        reset = 0;
        // Tag 0 prevents the stores from retiring while the loads execute.
        uops_in[0][`UOP_VALID] = 1;
        uops_in[0][`UOP_USES_RD] = 1;
        reserve(1, 1, `LSU_SW, 4);
        reserve(2, 2, `LSU_SB, 5);
        reserve(3, 3, `LSU_LW, 4);
        dispatch();
        reserve(0, 4, `LSU_LB, 5);
        dispatch();
        issue(0, 3, 0, 0);
        issue(1, 4, 0, 0);
        tick();
        foreach (issue_lsu[i]) issue_lsu[i] = 0;
        repeat (3) tick();
        if (reads || writes || cdb_out !== 0) $fatal(1, "Unresolved older store bypassed");
        issue(0, 1, 0, 32'h11223344);
        issue(1, 2, 0, 32'h80);
        tick();
        foreach (issue_lsu[i]) issue_lsu[i] = 0;
        repeat (4) tick();
        expect_message(2, 1, 4);
        expect_message(3, 1, 32'h11223344);
        expect_message(2, 2, 5);
        expect_message(3, 2, 32'h8000);
        expect_message(1, 4, 32'hffffff80);
        if (reads || writes) $fatal(1, "Store modified RAM before retirement");
        control_result = {2'b01, 6'd0, 32'd1};
        tick();
        control_result = 0;
        expect_message(1, 3, 32'h11228044);
        if (reads != 1 || writes != 2) $fatal(1, "Unexpected RAM traffic");
        repeat (3) tick();

        // A branch between two prepared stores authorizes only the older write.
        reserve(0, 5, `LSU_SH, 6);
        uops_in[1][`UOP_VALID] = 1;
        uops_in[1][`UOP_ROB_TAG] = 6;
        uops_in[1][`UOP_IS_BRANCH] = 1;
        reserve(2, 7, `LSU_SW, 4);
        dispatch();
        issue(0, 5, 0, 32'habcd);
        issue(1, 7, 0, 32'hdeadbeef);
        branch_valid = 1;
        branch_tag = 6;
        branch_next_pc = 32'h80;
        tick();
        foreach (issue_lsu[i]) issue_lsu[i] = 0;
        branch_valid = 0;
        expect_message(2, 5, 6);
        expect_message(3, 5, 32'habcd0000);
        tick();
        if (flush !== 1 || mem_we !== 4'b0001) $fatal(1, "Bad redirect retirement prefix");
        tick();
        repeat (2) tick();
        if (writes != 3 || memory.ram[1] !== 32'habcd8044)
            $fatal(1, "Wrong-path write or lost retiring store");

        reserve(0, 7, `LSU_SW, 1);
        dispatch();
        issue(0, 7, 0, 0);
        #1;
        if (issue_fault !== 1 || cdb_out !== 0) $fatal(1, "Bad store fault");
        tick();
        issue_lsu[0] = 0;
        repeat (3) tick();
        if (writes != 3 || cdb_out !== 0) $fatal(1, "Faulting store completed");
        reset = 1;
        tick();
        reset = 0;

        // Squash a younger synchronous read as the branch redirects.
        uops_in[0][`UOP_VALID] = 1;
        uops_in[0][`UOP_IS_BRANCH] = 1;
        reserve(1, 1, `LSU_LW, 4);
        dispatch();
        issue(0, 1, 0, 0);
        branch_valid = 1;
        branch_tag = 0;
        branch_next_pc = 32'h100;
        tick();
        branch_valid = 0;
        issue_lsu[0] = 0;
        tick();
        if (flush !== 1 || reads != 2) $fatal(1, "Expected redirect with read in flight");
        repeat (4) tick();
        if (cdb_out !== 0) $fatal(1, "Squashed load completed");
        reset = 1;
        tick();
        reset = 0;

        for (int group = 0; group < `LQ_SIZE/4; group++) begin
            for (int d = 0; d < 4; d++) reserve(d, group*4+d, `LSU_LW, 0);
            dispatch();
        end
        reserve(0, `LQ_SIZE, `LSU_SW, 0);
        reserve(1, `LQ_SIZE+1, `LSU_LW, 0);
        dispatch_fire = 1;
        #1;
        if (dispatch_ready !== 0) $fatal(1, "Mixed bundle accepted with full LQ");
        tick();
        uops_in[1] = 0;
        for (int group = 0; group < `SQ_SIZE/4; group++) begin
            for (int d = 0; d < 4; d++) reserve(d, `LQ_SIZE+group*4+d, `LSU_SW, 0);
            dispatch();
        end
        reserve(0, `LQ_SIZE+`SQ_SIZE, `LSU_SW, 0);
        #1;
        if (dispatch_ready !== 0) $fatal(1, "Full SQ accepted another store");
        $display("PASS tb_lsq");
        $finish;
    end
endmodule

`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_rob;
    logic clk = 0, reset = 1, dispatch_fire = 0;
    logic [`UOP_W-1:0] uops_in [4];
    logic [`CDB_W-1:0] CDB_in [4];
    always #5 clk = ~clk;
    initial #10000 $fatal(1, "Timeout");

    task automatic tick;
        @(posedge clk); #1;
    endtask

    task automatic idle;
        dispatch_fire = 0;
        foreach (uops_in[i]) uops_in[i] = 0;
        foreach (CDB_in[i]) CDB_in[i] = 0;
    endtask

    logic [1:0] issue_fault = 0;
    logic [5:0] fault_tag [2];
    logic branch_valid = 0;
    logic [5:0] branch_tag = 0;
    logic [31:0] branch_next_pc = 0;
    wire fault_stop, redirect_valid, stall;
    wire [31:0] fault_pc, fault_cause, redirect_pc;
    wire [5:0] head_out, retire_tag [4];
    wire [3:0] retire_valid, retire_we, mem_we, mem_w_mask [4];
    wire [4:0] retire_rd [4];
    wire [31:0] retire_data [4], mem_w_addr [4], mem_w_data [4];
    rob dut (.*);

    task automatic bundle(input int base);
        dispatch_fire = 1;
        foreach (uops_in[i]) begin
            uops_in[i] = 0;
            uops_in[i][`UOP_VALID] = 1;
            uops_in[i][`UOP_ROB_TAG] = (base + i) % `ROB_SIZE;
            uops_in[i][`UOP_PC] = 4*(base+i);
            uops_in[i][`UOP_USES_RD] = 1;
            uops_in[i][`UOP_RD] = i + 1;
        end
    endtask

    task automatic quiet;
        if ({retire_valid,retire_we,mem_we} !== 0) $fatal(1, "Unexpected retirement at %0t", $time);
    endtask

    initial begin
        idle();
        fault_tag[0] = 0;
        fault_tag[1] = 0;
        tick();
        quiet();
        reset = 0;
        bundle(0);
        uops_in[1][`UOP_IS_STORE] = 1;
        uops_in[1][`UOP_USES_RD] = 0;
        uops_in[1][`UOP_ALU_OP] = `LSU_SH;
        tick();
        idle();
        CDB_in[0] = {`CDB_NORMAL,6'd3,32'd33};
        CDB_in[1] = {`CDB_NORMAL,6'd2,32'd22};
        CDB_in[2] = {`CDB_STORE_DATA,6'd1,32'habcd0000};
        tick();
        idle();
        tick();
        quiet();
        CDB_in[0] = {`CDB_NORMAL,6'd0,32'd11};
        tick();
        idle();
        tick();
        if (retire_valid !== 1 || retire_we !== 1 || retire_data[0] !== 11 ||
            head_out !== 1 || mem_we !== 0) $fatal(1, "Incomplete store did not block retirement");
        CDB_in[3] = {`CDB_STORE_ADDR,6'd1,32'd6};
        tick();
        quiet();
        idle();
        tick();
        if (retire_valid !== 7 || retire_we !== 6 || mem_we !== 1 || mem_w_addr[0] !== 6 ||
            mem_w_mask[0] !== 12 || mem_w_data[0] !== 32'habcd0000 ||
            retire_data[1] !== 22 || retire_data[2] !== 33 || head_out !== 4)
            $fatal(1, "Store or younger retirement mismatch");
        tick();
        quiet();

        // Start at tag 4 to exercise wraparound.
        for (int base = 4; base < 4+`ROB_SIZE; base += 4) begin
            if (stall !== 0) $fatal(1, "Early stall at %0d", base);
            bundle(base);
            tick();
            quiet();
        end
        if (stall !== 1) $fatal(1, "Missing full stall");
        idle();
        for (int base = 4; base <= 4+`ROB_SIZE; base += 4) begin
            foreach (CDB_in[i]) begin
                CDB_in[i] = 0;
                if (base < 4+`ROB_SIZE) begin
                    CDB_in[i][`CDB_TYPE] = `CDB_NORMAL;
                    CDB_in[i][`CDB_TAG] = (base + i) % `ROB_SIZE;
                    CDB_in[i][`CDB_VALUE] = 100 + base + i;
                end
            end
            tick();
            if (base == 4) quiet();
            else begin
                if (retire_valid !== 15 || retire_we !== 15 || mem_we !== 0 || stall !== 0)
                    $fatal(1, "Retirement width or capacity failed at %0d", base);
                foreach (retire_tag[i])
                    if (retire_tag[i] !== ((base-4+i) % `ROB_SIZE) || retire_rd[i] !== i+1 ||
                        retire_data[i] !== 100+base-4+i) $fatal(1, "Bad wrap at %0d lane %0d", base, i);
            end
        end
        if (head_out !== 4) $fatal(1, "Head did not wrap");

        // An older instruction can retire ahead of a fault, younger ones cannot.
        bundle(4);
        uops_in[1][`UOP_IS_LOAD] = 1;
        tick();
        idle();
        issue_fault = 2;
        fault_tag[1] = 5;
        CDB_in[0] = {`CDB_NORMAL,6'd6,32'd9};
        tick();
        issue_fault = 0;
        if (fault_stop !== 0) $fatal(1, "Premature fault");
        CDB_in[0] = {`CDB_NORMAL,6'd4,32'd8};
        tick();
        idle();
        tick();
        if (retire_valid !== 1 || retire_tag[0] !== 4 || fault_stop !== 1 ||
            fault_pc !== 20 || fault_cause !== 4) $fatal(1, "Imprecise fault");
        repeat (3) begin tick(); quiet(); end
        reset = 1;
        tick();
        quiet();
        if (head_out !== 0 || stall !== 0 || fault_stop !== 0) $fatal(1, "Reset failed");
        // Resolve alongside all four results. A taken branch must truncate the bundle.
        for (int lane=0; lane<4; lane++) begin
            for (int taken=0; taken<2; taken++) begin
                reset=1;
                tick();
                reset=0;
                bundle(0);
                uops_in[lane][`UOP_IS_BRANCH]=1;
                tick();
                idle();
                branch_tag=lane;
                branch_next_pc=taken ? 32'h100 : 4*(lane+1);
                branch_valid=1;
                foreach (CDB_in[i]) CDB_in[i]={`CDB_NORMAL,6'(i),32'(4*(i+1))};
                tick();
                branch_valid=0;
                idle();
                tick();
                if (redirect_valid!==taken[0] || (taken && redirect_pc!==32'h100) ||
                    retire_valid!==(taken ? ((2<<lane)-1) : 15) ||
                    retire_data[lane]!==4*(lane+1)) $fatal(1,"redirect prefix lane=%d",lane);
                tick();
                quiet();
                if (dut.free_counter!==`ROB_SIZE || redirect_valid) $fatal(1,"incomplete recovery");
            end
        end
        $display("PASS tb_rob");
        $finish;
    end
endmodule

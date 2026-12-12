`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_rs;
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

    logic flush = 0, mul_ready = 0;
    logic [1:0] int_ready = 0;
    logic [5:0] head_in = 62;
    logic [63:0] value_in [4];
    wire dispatch_ready;
    wire [`RS_W-1:0] issue_int [2], issue_mul, issue_lsu [2];
    rs dut (.*);

    task automatic put(input int i, input logic [5:0] tag, input logic [2:0] fu);
        uops_in[i] = 0;
        uops_in[i][`UOP_VALID] = 1;
        uops_in[i][`UOP_ROB_TAG] = tag;
        uops_in[i][`UOP_FU_TYPE] = fu;
        uops_in[i][`UOP_USES_RS2] = 1;
        value_in[i] = {32'd11, 32'd7};
    endtask

    initial begin
        idle();
        tick();
        reset = 0;
        put(0, 62, `FU_ALU);
        put(1, 63, `FU_ALU);
        put(2, 0, `FU_ALU);
        put(3, 1, `FU_MUL);
        uops_in[0][`UOP_Q1_VALID] = 1;
        uops_in[0][`UOP_Q1_TAG] = 60;
        uops_in[1][`UOP_USES_RS2] = 0;
        uops_in[1][`UOP_IMM] = -9;
        uops_in[3][`UOP_Q2_VALID] = 1;
        uops_in[3][`UOP_Q2_TAG] = 61;
        CDB_in[0] = {`CDB_NORMAL, 6'd61, 32'd23};
        dispatch_fire = 1;
        tick();
        idle();
        CDB_in[1] = {`CDB_STORE_ADDR, 6'd60, 32'd77};
        tick();
        if (issue_int[0][88:82] !== {1'b1,6'd63} || issue_int[1][88:82] !== {1'b1,6'd0} ||
            issue_int[0][31:0] !== -9 || issue_mul[88:82] !== {1'b1,6'd1} ||
            issue_mul[31:0] !== 23) $fatal(1, "Age, immediate or dispatch wakeup failed");
        tick();
        if (issue_int[0][88:82] !== {1'b1,6'd63} || issue_mul[88] !== 1)
            $fatal(1, "Blocked issue was dropped");
        int_ready = 3;
        mul_ready = 1;
        tick();
        if ({issue_int[0][88],issue_int[1][88],issue_mul[88]} !== 0)
            $fatal(1, "Store packet woke a source or accepted issue repeated");
        idle();
        CDB_in[3] = {`CDB_NORMAL, 6'd60, 32'd88};
        put(0, 2, `FU_LSU);
        put(1, 3, `FU_LSU);
        dispatch_fire = 1;
        tick();
        idle();
        tick();
        if (issue_int[0][88:82] !== {1'b1,6'd62} || issue_int[0][70:39] !== 88 ||
            issue_lsu[0][88:82] !== {1'b1,6'd2} || issue_lsu[1][88:82] !== {1'b1,6'd3})
            $fatal(1, "Wakeup or dual LSU issue failed");

        // Fill the multiplier bank with unresolved operations.
        for (int base = 0; base < `RS_MUL_SIZE; base += 4) begin
            for (int i = 0; i < 4; i++) begin
                put(i, base + i + 4, `FU_MUL);
                uops_in[i][`UOP_Q1_VALID] = 1;
                uops_in[i][`UOP_Q1_TAG] = 3;
            end
            #1;
            if (dispatch_ready !== 1) $fatal(1, "Early stall");
            dispatch_fire = 1;
            tick();
        end
        dispatch_fire = 0;
        if (dispatch_ready !== 0) $fatal(1, "Full bank accepted more work");
        flush = 1;
        tick();
        flush = 0;
        #1;
        if (dispatch_ready !== 1 || issue_mul[88] !== 0 || issue_lsu[0][88] !== 0 ||
            issue_lsu[1][88] !== 0 || issue_int[0][88] !== 0 || issue_int[1][88] !== 0)
            $fatal(1, "Flush failed");
        $display("PASS tb_rs");
        $finish;
    end
endmodule

`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_rat;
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

    logic flush = 0;
    logic [5:0] recovery_head = `ROB_SIZE-1;
    logic [31:0] arf_regs [32];
    wire [`UOP_W-1:0] uops_out [4];
    wire [63:0] value_out [4];
    rat dut (.*);

    task automatic rename_op(input int lane, input logic [4:0] rd, rs1, rs2);
        uops_in[lane][`UOP_VALID] = 1;
        uops_in[lane][`UOP_USES_RD] = 1;
        uops_in[lane][`UOP_RD] = rd;
        uops_in[lane][`UOP_RS1] = rs1;
        uops_in[lane][`UOP_RS2] = rs2;
    endtask

    initial begin
        idle();
        foreach (arf_regs[r]) arf_regs[r] = r * 10;
        tick();
        reset = 0;
        rename_op(0, 5, 0, 0);
        rename_op(2, 5, 5, 0);
        rename_op(3, 0, 5, 5);
        tick(); // No acceptance yet.
        if (uops_out[0][`UOP_ROB_TAG] !== 0 || uops_out[2][`UOP_ROB_TAG] !== 1 ||
            uops_out[3][`UOP_ROB_TAG] !== 2 || uops_out[0][`UOP_Q1_VALID] !== 0 ||
            uops_out[2][`UOP_Q1_VALID] !== 1 || uops_out[2][`UOP_Q1_TAG] !== 0 ||
            uops_out[3][`UOP_Q1_VALID] !== 1 || uops_out[3][`UOP_Q1_TAG] !== 1 ||
            uops_out[3][`UOP_Q2_VALID] !== 1 || uops_out[3][`UOP_Q2_TAG] !== 1)
            $fatal(1, "Sparse allocation or intra-bundle dependency failed");
        dispatch_fire = 1;
        tick();
        idle();
        rename_op(0, 5, 5, 0);
        CDB_in[0] = {`CDB_NORMAL, 6'd0, 32'd42};
        CDB_in[1] = {`CDB_STORE_DATA, 6'd1, 32'd99};
        tick();
        if (uops_out[0][`UOP_Q1_VALID] !== 1 || uops_out[0][`UOP_Q1_TAG] !== 1 ||
            uops_out[0][`UOP_Q2_VALID] !== 0 || value_out[0][63:32] !== 0)
            $fatal(1, "Stale writeback, store filtering or x0 failed");
        dispatch_fire = 1;
        CDB_in[1] = {`CDB_NORMAL, 6'd1, 32'd77};
        tick();
        idle();
        rename_op(0, 0, 5, 5);
        #1;
        if (uops_out[0][`UOP_Q1_VALID] !== 1 || uops_out[0][`UOP_Q1_TAG] !== 3)
            $fatal(1, "New mapping lost to simultaneous writeback");
        CDB_in[3] = {`CDB_NORMAL, 6'd3, 32'd123};
        tick();
        if (value_out[0] !== {32'd123,32'd123} || uops_out[0][`UOP_Q1_VALID] !== 0 ||
            uops_out[0][`UOP_Q2_VALID] !== 0) $fatal(1, "Normal wakeup failed");
        flush = 1;
        dispatch_fire = 1;
        tick();
        flush = 0;
        rename_op(1, 6, 0, 0);
        #1;
        if (value_out[0] !== {32'd50,32'd50} || uops_out[0][`UOP_ROB_TAG] !== `ROB_SIZE-1 ||
            uops_out[1][`UOP_ROB_TAG] !== 0) $fatal(1, "Recovery or wrap failed");
        $display("PASS tb_rat");
        $finish;
    end
endmodule

`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_writeback;
    wire wide_done, narrow_done;
    writeback_case #(.LANES(4)) wide(wide_done);
    writeback_case #(.LANES(2)) narrow(narrow_done);
    initial begin
        wait (wide_done && narrow_done);
        $display("PASS tb_writeback");
        $finish;
    end
    initial #2000 $fatal(1, "Writeback timeout");
endmodule

module writeback_case #(parameter int LANES = 4) (output logic done);
    logic clk = 0, reset = 1, dispatch_valid = 0, branch_valid = 0;
    logic [143:0] uops_in [4];
    wire [39:0] CDB [4];
    wire dispatch_ready, redirect_valid;
    wire [3:0] retire_valid;
    wire [3:0] mem_we, mem_w_mask [4];
    wire [31:0] mem_w_addr [4], mem_w_data [4];
    int store_packets = 0, store_writes = 0;
    wire [5:0] retire_tag [4];
    logic [31:0] expected [64];
    logic [63:0] seen = 0;
    int retired = 0;
    always #5 clk = ~clk;
    // Direct component wiring for decoded-uop stimulus and branch injection.
    localparam int CDB_LANES = LANES, MEM_DEPTH = 4096;
    wire [5:0] branch_tag = 6'd8;
    wire [31:0] branch_next_pc = 32'h100;
    wire [31:0] read_word = 32'd19;
    wire [31:0] redirect_pc, read_addr, retire_data [4];
    wire [4:0] retire_rd [4];
    wire [3:0] retire_we;
    wire [1:0] issue_fault;
    wire read_valid;
    // Active lanes occupy the low indices of the existing four-lane consumer ports.
    wire [`CDB_W-1:0] active_bus [CDB_LANES];
    for (genvar k = 0; k < `N_CDB; k++) begin
        if (k < CDB_LANES) assign CDB[k] = active_bus[k];
        else assign CDB[k] = '0;
    end
    if (CDB_LANES < 1 || CDB_LANES > `N_CDB)
        initial $fatal(1, "CDB_LANES must fit the consumer ports");

    wire [`ROB_TAG_W-1:0] head;
    wire rob_stall, rs_space, lsq_space;
    assign dispatch_ready = !reset && !redirect_valid && !rob_stall && rs_space && lsq_space;
    wire dispatch_fire = dispatch_valid && dispatch_ready;
    wire [`UOP_W-1:0] renamed [`DISPATCH_WIDTH];
    wire [63:0] operands [`DISPATCH_WIDTH];
    wire [31:0] registers [32];
    logic [31:0] committed [32];
    always_comb begin
        foreach (committed[r]) committed[r] = registers[r];
        foreach (retire_rd[d])
            if (retire_we[d] && retire_rd[d] != 0) committed[retire_rd[d]] = retire_data[d];
    end
    arf architectural (.clk, .reset, .we(retire_we), .w_addr(retire_rd), .w_data(retire_data),
        .all_regs(registers), .r_addr0(5'd0), .r_addr1(5'd0), .r_data0(), .r_data1());
    rat rename_stage (.clk, .reset, .flush(redirect_valid), .recovery_head(head), .dispatch_fire,
        .uops_in, .arf_regs(committed), .CDB_in(CDB), .uops_out(renamed), .value_out(operands));

    wire [`RS_W-1:0] issue_int [2], issue_mul, issue_lsu [2];
    wire [`N_CDB_SOURCES-1:0] request, grant;
    wire [`CDB_W-1:0] packets [`N_CDB_SOURCES];
    wire mul_ready;
    rs stations (.clk, .reset, .flush(redirect_valid), .dispatch_fire, .dispatch_ready(rs_space),
        .head_in(head), .CDB_in(CDB), .uops_in(renamed), .value_in(operands),
        .int_ready(grant[1:0]), .mul_ready, .issue_int, .issue_mul, .issue_lsu);
    for (genvar g = 0; g < 2; g++) begin : integer_lanes
        wire [`ROB_TAG_W-1:0] tag;
        wire [31:0] value;
        alu execute (.issue_int(issue_int[g]), .ROB_tag(tag), .Value(value));
        assign request[g] = issue_int[g][88];
        assign packets[g] = {`CDB_NORMAL, tag, value};
    end
    wire [`ROB_TAG_W-1:0] mul_tag;
    wire [31:0] product;
    mul multiply (.clk, .reset, .flush(redirect_valid), .in_valid(issue_mul[88]),
        .in_ready(mul_ready), .in_tag(issue_mul[87:82]), .opcode(issue_mul[81:78]),
        .A(issue_mul[70:39]), .B(issue_mul[31:0]), .out_ready(grant[2]),
        .out_valid(request[2]), .out_tag(mul_tag), .Y(product));
    assign packets[2] = {`CDB_NORMAL, mul_tag, product};
    assign request[3] = packets[3][`CDB_TYPE] != `CDB_IDLE;
    lsq #(.MEM_DEPTH(MEM_DEPTH)) memory_queue (.clk, .reset, .flush(redirect_valid),
        .rob_head(head), .dispatch_fire, .dispatch_ready(lsq_space), .uops_in(renamed),
        .issue_lsu, .issue_fault, .read_valid, .read_addr, .read_word,
        .cdb_out(packets[3]), .cdb_ready(grant[3]), .retire_valid, .retire_tag, .mem_we, .mem_w_addr);
    cdb_arbiter #(.LANES(CDB_LANES)) arbiter (.clk, .reset, .flush(redirect_valid),
        .request, .packet(packets), .grant, .broadcast(active_bus));
    wire [5:0] fault_tag [2];
    for (genvar f = 0; f < 2; f++) assign fault_tag[f] = issue_lsu[f][87:82];
    rob retirement (.issue_fault, .fault_tag, .fault_stop(), .fault_pc(), .fault_cause(),
        .clk, .reset, .dispatch_fire, .uops_in(renamed), .CDB_in(CDB),
        .branch_valid, .branch_tag, .branch_next_pc, .head_out(head), .stall(rob_stall),
        .retire_valid, .retire_tag, .retire_we, .retire_rd, .retire_data,
        .mem_we, .mem_w_addr, .mem_w_data, .mem_w_mask, .redirect_valid, .redirect_pc);

    always @(posedge clk) begin
        foreach (CDB[k]) begin
            logic [5:0] tag;
            tag = CDB[k][`CDB_TAG];
            if (CDB[k][`CDB_TYPE] inside {`CDB_STORE_ADDR, `CDB_STORE_DATA}) begin
                if (store_packets == 0 && CDB[k] !== {`CDB_STORE_ADDR, 6'd10, 32'd5})
                    $fatal(1, "Incorrect store address");
                if (store_packets == 1 && CDB[k] !== {`CDB_STORE_DATA, 6'd10, 32'h0e00})
                    $fatal(1, "Incorrect store data");
                store_packets++;
            end else if (CDB[k] !== 0) begin
                if (redirect_valid || CDB[k][`CDB_TYPE] !== `CDB_NORMAL ||
                    seen[tag] !== 0 || CDB[k][31:0] !== expected[tag])
                    $fatal(1, "Bad packet %h on %d-lane backend", CDB[k], LANES);
                seen[tag] = 1;
            end
            if (mem_we[k]) begin
                if (store_packets != 2 || retire_tag[k] !== 10 || !retire_valid[k] ||
                    mem_w_addr[k] !== 5 || mem_w_mask[k] !== 4'b0010 || mem_w_data[k] !== 32'h0e00)
                    $fatal(1, "Bad retired byte write");
                store_writes++;
            end
            if (retire_valid[k]) begin
                if (retire_tag[k] !== retired[5:0]) $fatal(1, "Out-of-order retirement");
                retired++;
            end
        end
    end

    task automatic send;
        dispatch_valid = 1;
        #1;
        if (!dispatch_ready) $fatal(1, "Unexpected stall");
        @(negedge clk);
        dispatch_valid = 0;
        foreach (uops_in[i]) uops_in[i] = 0;
    endtask

    task automatic op(input int lane, rd, rs1, imm, input logic [2:0] fu);
        uops_in[lane][`UOP_VALID] = 1;
        uops_in[lane][`UOP_USES_RD] = 1;
        uops_in[lane][`UOP_RD] = rd;
        uops_in[lane][`UOP_RS1] = rs1;
        uops_in[lane][`UOP_IMM] = imm;
        uops_in[lane][`UOP_FU_TYPE] = fu;
        if (fu == `FU_MUL) begin
            uops_in[lane][`UOP_ALU_OP] = `ALU_MUL;
            uops_in[lane][`UOP_USES_RS2] = 1;
            uops_in[lane][`UOP_RS2] = rs1;
        end else if (fu == `FU_LSU) begin
            uops_in[lane][`UOP_IS_LOAD] = 1;
            uops_in[lane][`UOP_ALU_OP] = `LSU_LW;
        end
    endtask

    initial begin
        done = 0;
        foreach (uops_in[i]) uops_in[i] = 0;
        expected[0] = 19;
        expected[1] = 0;
        expected[2] = 0;
        expected[3] = 7;
        expected[4] = 11;
        expected[5] = 10;
        expected[6] = 13;
        expected[7] = 169;
        @(negedge clk);
        reset = 0;
        op(0, 1, 0, 0, `FU_LSU);
        send();
        op(0, 2, 0, 0, `FU_MUL);
        send();
        op(0, 3, 0, 0, `FU_MUL);
        send();
        @(negedge clk);
        op(0, 4, 0, 7, `FU_ALU);
        op(1, 5, 0, 11, `FU_ALU);
        send();
        @(negedge clk);
        if (request !== 4'b1111) $fatal(1, "Missing simultaneous producer");
        // Read the old x4 on its broadcast edge, then replace its mapping.
        op(0, 6, 4, 3, `FU_ALU);
        op(1, 4, 0, 13, `FU_ALU);
        send();
        op(0, 7, 4, 0, `FU_MUL);
        send();
        repeat (16) @(negedge clk);
        if (seen !== 64'hff || retired != 8 || registers[7] !== 169)
            $fatal(1, "Lost writeback or bad rename priority");

        // Issue a wrong-path multiply and load. Resolve before either can retire.
        uops_in[0][`UOP_VALID] = 1;
        uops_in[0][`UOP_IS_BRANCH] = 1;
        op(1, 8, 4, 0, `FU_MUL);
        op(2, 9, 0, 0, `FU_LSU);
        send();
        repeat (2) @(negedge clk);
        branch_valid = 1;
        @(negedge clk);
        branch_valid = 0;
        @(negedge clk);
        if (!redirect_valid) $fatal(1, "Missing redirect");
        @(negedge clk);
        expected[9] = 14;
        op(0, 8, 4, 1, `FU_ALU);
        send();
        repeat (10) @(negedge clk);
        if (seen !== 64'h2ff || retired != 10 || registers[8] !== 14)
            $fatal(1, "Tag reuse failed");
        // SB x8, 5(x0) uses the recovered register value and two separate grants.
        uops_in[0][`UOP_VALID] = 1;
        uops_in[0][`UOP_IS_STORE] = 1;
        uops_in[0][`UOP_FU_TYPE] = `FU_LSU;
        uops_in[0][`UOP_ALU_OP] = `LSU_SB;
        uops_in[0][`UOP_USES_RS2] = 1;
        uops_in[0][`UOP_RS2] = 8;
        uops_in[0][`UOP_IMM] = 5;
        send();
        repeat (10) @(negedge clk);
        if (store_packets != 2 || store_writes != 1 || retired != 11)
            $fatal(1, "Store grant or retirement count mismatch");
        done = 1;
    end
endmodule

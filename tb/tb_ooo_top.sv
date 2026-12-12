`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_ooo_top;
    wire wide_done, narrow_done;
    top_case #(4) wide(wide_done);
    top_case #(2) narrow(narrow_done);
    initial begin
        wait (wide_done && narrow_done);
        $display("PASS tb_ooo_top");
        $finish;
    end
    initial #10000 $fatal(1, "Core timeout, retired %0d / %0d", wide.count, narrow.count);
endmodule

module top_case #(parameter int LANES = 4) (output logic done);
    logic clk = 0, reset = 1;
    always #5 clk = ~clk;
    wire [3:0] retire_valid, retire_we, mem_we, mem_w_mask [4];
    wire [5:0] retire_tag [4];
    wire [4:0] retire_rd [4];
    wire [31:0] retire_data [4], mem_w_addr [4], mem_w_data [4];
    wire redirect_valid, fault_stop;
    wire [31:0] redirect_pc, fault_pc, fault_cause;
    ooo_top #(.CDB_LANES(LANES)) dut (.*);

    int count, length, stalls;
    logic [31:0] result [128], address [128];
    logic [3:0] mask [128];
    logic held;
    logic [31:0] held_pc;

    // Follow the first independent ADDI (tag zero) across the pipeline.
    initial begin
        @(negedge reset);
        @(negedge clk);
        if (dut.decode_valid[0] !== 1 || dut.dispatch_valid !== 0)
            $fatal(1, "Expected fetch before decode");
        @(negedge clk);
        if (dut.dispatch_fire !== 1 || dut.uops_in[0][`UOP_PC] !== 0)
            $fatal(1, "Expected decoded first bundle");
        @(negedge clk);
        if (dut.issue_int[0][88] !== 0) $fatal(1, "Issue bypassed RS allocation");
        @(negedge clk);
        if (dut.issue_int[0][88:82] !== {1'b1, 6'd0} || dut.request[0] !== 0)
            $fatal(1, "Expected RS issue before execution result");
        @(negedge clk);
        if (dut.packets[0] !== {`CDB_NORMAL, 6'd0, 32'd7} || dut.CDB[0] !== 0)
            $fatal(1, "Expected ALU result before arbitration");
        @(negedge clk);
        if (dut.CDB[0] !== {`CDB_NORMAL, 6'd0, 32'd7})
            $fatal(1, "Missing registered broadcast");
        @(negedge clk);
        if (dut.retirement.ROB_reg[0][8] !== 1 ||
            dut.retirement.ROB_reg[0][136:105] !== 32'd7)
            $fatal(1, "Missing ROB completion");
    end

    // Expected trace in program order. Store values are already byte-aligned.
    task automatic emit(input logic [31:0] instr, value,
                        input logic [3:0] enables = 0, input logic [31:0] addr = 0);
        dut.fetch.imem[length] = instr;
        result[length] = value;
        mask[length] = enables;
        address[length] = addr;
        length++;
    endtask

    always @(posedge clk) begin
        if (reset) begin
            count = 0;
            stalls = 0;
            held = 0;
        end else begin
            if (redirect_valid !== 0) $fatal(1, "Unexpected redirect to %h", redirect_pc);
            if (held && dut.fetch_pc[0] !== held_pc) $fatal(1, "Skipped stalled bundle");
            held = dut.frontend_stall && !fault_stop;
            held_pc = dut.fetch_pc[0];
            if (held) stalls++;
            foreach (dut.uops_in[i])
                if (dut.uops_in[i][`UOP_VALID] && dut.uops_in[i][`UOP_IS_BRANCH])
                    $fatal(1, "Control flow unsupported");
            for (int i = 0; i < 4; i++) begin
                if (retire_valid[i]) begin
                    if (count >= length || retire_tag[i] !== count % `ROB_SIZE)
                        $fatal(1, "Unexpected retirement at %0d", count);
                    if (mem_we[i] !== (mask[count] != 0) ||
                        retire_we[i] !== (mask[count] == 0))
                        $fatal(1, "Bad enables at %0d", count);
                    if (mem_we[i]) begin
                        if (mem_w_addr[i] !== address[count] || mem_w_mask[i] !== mask[count] ||
                            mem_w_data[i] !== result[count]) $fatal(1, "Bad store at %0d", count);
                    end else if (retire_rd[i] !== dut.fetch.imem[count][11:7] ||
                                 retire_data[i] !== result[count])
                        $fatal(1, "Lanes %0d op %0d got %h expected %h", LANES, count,
                               retire_data[i], result[count]);
                    count++;
                end else if (mem_we[i] || retire_we[i]) $fatal(1, "Stray write");
            end
        end
    end

    initial begin
        done = 0;
        foreach (dut.fetch.imem[i]) dut.fetch.imem[i] = `OPC_NOP;
        length = 0;
        emit(32'h00700093, 7);             // addi x1,x0,7
        emit(32'h00300113, 3);             // addi x2,x0,3
        emit(32'h022081b3, 21);            // mul x3,x1,x2
        emit(32'h00118233, 28);            // add x4,x3,x1
        emit(32'h00402023, 28, 15, 0);     // sw x4,0(x0)
        emit(32'h00002283, 28);            // lw x5,0(x0)
        emit(32'h12345337, 32'h12345000);  // lui x6,0x12345
        emit(32'h00001397, 32'h101c);      // auipc x7,1
        emit(32'hfff00413, '1);            // addi x8,x0,-1
        emit(32'h008000a3, 32'hffffff00, 2, 1); // sb x8,1(x0)
        emit(32'h00801123, 32'hffff0000, 12, 2); // sh x8,2(x0)
        emit(32'h00100483, '1);            // lb x9,1(x0)
        emit(32'h00104503, 255);           // lbu x10,1(x0)
        emit(32'h00201583, '1);            // lh x11,2(x0)
        emit(32'h00002603, 32'hffffff1c);  // lw x12,0(x0)
        dut.memory.ram[1] = 32'h89abcdef;
        emit(32'h00402783, 32'h89abcdef);  // lw x15,4(x0), no matching store
        repeat (64) emit(32'h022086b3, 21); // mul x13,x1,x2
        dut.fetch.imem[length] = 32'h00102703;   // misaligned lw
        dut.fetch.imem[length+1] = 32'h00102023; // younger sw
        repeat (3) @(negedge clk);
        reset = 0;
        wait (fault_stop);
        repeat (5) @(negedge clk);
        if (fault_pc !== length*4 || fault_cause !== 4 || count != length ||
            stalls == 0 || dut.memory.ram[0] !== 32'hffffff1c)
            $fatal(1, "Load fault or trace mismatch, retired %0d", count);

        reset = 1;
        repeat (2) @(negedge clk);
        if (retire_valid !== 0 || mem_we !== 0 || retire_we !== 0 ||
            fault_stop !== 0 || dut.registers[1] !== 0) $fatal(1, "Reset failed");
        length = 0;
        emit(32'h00700093, 7);
        dut.fetch.imem[1] = 32'h00102123; // misaligned sw x1,2(x0)
        dut.fetch.imem[2] = 32'h00102023; // younger sw
        reset = 0;
        wait (fault_stop);
        repeat (5) @(negedge clk);
        if (fault_pc !== 4 || fault_cause !== 6 || count != 1 ||
            dut.memory.ram[0] !== 32'hffffff1c) $fatal(1, "Store fault mismatch");
        done = 1;
    end
endmodule

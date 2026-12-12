`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_frontend;
    bit clk, reset=1, stall, redirect;
    always #5 clk=!clk;
    wire [31:0] pc[4], instr[4];
    wire valid[4];
    wire [`UOP_W-1:0] decoded[4], renamed[4];
    wire [63:0] operands[4];
    logic [31:0] regs[32];
    logic [`CDB_W-1:0] cdb[4];
    wire fire=!reset && !stall && !redirect && decoded[0][`UOP_VALID];

    fetch_unit fetch(.clk,.reset,.stall,.redirect_valid(redirect),.redirect_pc(32'h100),
                     .fetch_pc(pc),.fetch_instr(instr),.fetch_valid(valid));
    decode_stage decode(.clk,.reset,.stall,.flush(redirect),.fetch_pc(pc),.fetch_instr(instr),
                        .fetch_valid(valid),.uop_bundle(decoded));
    rat rename_stage(.clk,.reset,.flush(redirect),.recovery_head(6'd4),.dispatch_fire(fire),
                     .uops_in(decoded),.arf_regs(regs),.CDB_in(cdb),.uops_out(renamed),.value_out(operands));

    initial begin
        foreach(fetch.imem[i]) fetch.imem[i]=`OPC_NOP;
        foreach(regs[i]) regs[i]=0;
        foreach(cdb[i]) cdb[i]=0;
        fetch.imem[0]=32'h00100093; // x1 = 1
        fetch.imem[1]=32'h00208113; // x2 reads x1
        fetch.imem[2]=32'h00300093; // replace x1
        fetch.imem[3]=32'h002081b3; // x3 reads newest x1 and x2
        fetch.imem[64]=32'h00108213;
        repeat(2) @(negedge clk);
        reset=0;
        @(negedge clk);
        stall=1;
        repeat(3) begin
            @(negedge clk);
            if(pc[0]!==16 || decoded[0][`UOP_PC]!==0 || rename_stage.tail!==0)
                $fatal(1,"held bundle changed or allocated early");
        end
        if(renamed[1][`UOP_Q1_TAG]!==0 || !renamed[1][`UOP_Q1_VALID] ||
           renamed[3][`UOP_Q1_TAG]!==2 || renamed[3][`UOP_Q2_TAG]!==1)
            $fatal(1,"wrong intra-bundle writer");
        stall=0;
        @(negedge clk);
        if(rename_stage.tail!==4) $fatal(1,"held bundle accepted wrong number of times");
        stall=1;
        redirect=1;
        regs[1]=42;
        @(negedge clk);
        if(pc[0]!==32'h100 || decoded[0][`UOP_VALID]) $fatal(1,"flush lost to stall");
        redirect=0;
        stall=0;
        @(negedge clk);
        if(renamed[0][`UOP_PC]!==32'h100 || renamed[0][`UOP_ROB_TAG]!==4 ||
           renamed[0][`UOP_Q1_VALID] || operands[0][31:0]!==42) $fatal(1,"recovery mapping");
        $display("PASS tb_frontend");
        $finish;
    end
endmodule

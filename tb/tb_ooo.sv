`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_ooo #(parameter LANES=4);
    bit clk, reset=1;
    always #5 clk=!clk;
    ooo_top #(.CDB_LANES(LANES)) dut(.clk,.reset);
    logic [31:0] rom [1024], owner_instr [64], load_addr [64];
    bit owned[64], have_load[64];
    logic [5:0] sampled_head;
    logic [`ROB_W-1:0] entry[4];
    integer trace_fd, meta_fd;
    int unsigned count, cycles, idle, histogram[5];
    integer limit=256, total_limit=640256, stop_cause=4;
    integer imem_words, data_words;
    logic [31:0] stop_pc, successor=0;
    string imem_file, data_file, out_dir=".";
`ifdef ISS_DPI
    import "DPI-C" function chandle rv_create(string imem,string dmem);
    import "DPI-C" function int rv_commit(chandle model,int unsigned pc,instr,npc,rd,value,size,addr,data,int is_load);
    import "DPI-C" function int rv_terminal(chandle model,int unsigned pc,cause);
    import "DPI-C" function void rv_destroy(chandle model);
    import "DPI-C" function void rv_reset(chandle model);
    chandle model;
    bit corrupt_dpi;
`endif

    function automatic integer open_out(input string path);
        open_out=$fopen({out_dir,"/",path},"w");
        if(!open_out) $fatal(1,"cannot write %s",path);
    endfunction

    `include "ooo_checks.svh"

    initial begin
        count=0; idle=0; cycles=0;
        foreach(histogram[i]) histogram[i]=0;
        if(!$value$plusargs("OUT=%s",out_dir)) out_dir=".";
        if(!$value$plusargs("IMEM=%s",imem_file) || !$value$plusargs("DMEM=%s",data_file) ||
           !$value$plusargs("IWORDS=%d",imem_words) || !$value$plusargs("DWORDS=%d",data_words) ||
           !$value$plusargs("STOP_PC=%h",stop_pc)) $fatal(1,"missing image or endpoint");
        if(imem_words<1 || imem_words>1024 || data_words<0 || data_words>4096) $fatal(1,"invalid image size");
        if(!$value$plusargs("CAUSE=%d",stop_cause)) stop_cause=4;
        if(!$value$plusargs("WATCHDOG=%d",limit)) limit=256;
        if(!$value$plusargs("CYCLES=%d",total_limit)) total_limit=640256;
        foreach(rom[i]) rom[i]=32'h13;
        $readmemh(imem_file,rom,0,imem_words-1);
        foreach(rom[i]) dut.fetch.imem[i]=rom[i];
        foreach(dut.memory.ram[i]) dut.memory.ram[i]=0;
        if(data_words) $readmemh(data_file,dut.memory.ram,0,data_words-1);
`ifdef ISS_DPI
        model=rv_create(imem_file,data_file);
        if(model==null) $fatal(1,"DPI initialization failed");
        corrupt_dpi=$test$plusargs("CORRUPT_DPI");
        if($test$plusargs("CHECK_RESET")) begin
            chandle second;
            second=rv_create(imem_file,data_file);
            if(second==null) $fatal(1,"second DPI model failed");
            if(!rv_commit(second,0,32'hfff00093,4,1,32'hffffffff,0,0,0,0)) $fatal(1,"DPI first step");
            rv_reset(second);
            if(!rv_commit(second,0,32'hfff00093,4,1,32'hffffffff,0,0,0,0)) $fatal(1,"DPI reset");
            rv_destroy(second);
        end
`endif
        trace_fd=open_out("actual.csv");
        meta_fd=open_out("lanes.csv");
        $fdisplay(trace_fd,"seq,pc,instr,rd,rd_value,store_addr,store_data,store_size,load_addr,next_pc");
        $fdisplay(meta_fd,"seq,cycle,lane,tag");
        repeat(3) @(negedge clk);
        #1 reset=0;
    end

    always @(posedge clk) if(!reset) begin
        sampled_head=dut.head;
        foreach(entry[i]) entry[i]=dut.retirement.ROB_reg[(int'(dut.head)+i)%`ROB_SIZE];
        if(dut.redirect_valid) begin
            foreach(owned[i]) begin owned[i]=0; have_load[i]=0; end
        end else check_transfers();
        if(dut.dispatch_fire) foreach(dut.renamed[i]) if(dut.renamed[i][`UOP_VALID]) begin
            logic [5:0] tag;
            logic [31:0] pc;
            tag=dut.renamed[i][`UOP_ROB_TAG];
            pc=dut.renamed[i][`UOP_PC];
            if($isunknown({tag,pc}) || tag>=`ROB_SIZE || owned[tag] || pc[1:0]!=0 ||
               pc>=4096 || dut.renamed[i][`UOP_INSTR] !== rom[pc>>2]) $fatal(1,"allocation pc=%h tag=%d",pc,tag);
            owned[tag]=1; owner_instr[tag]=dut.renamed[i][`UOP_INSTR]; have_load[tag]=0;
            issued[tag]=0; completions[tag]=0; generations[tag]++;
        end
        foreach(dut.issue_lsu[i]) if(dut.memory_queue.issue_hit[i]) begin
            logic [5:0] tag;
            tag=dut.issue_lsu[i][87:82];
            if(!owned[tag]) $fatal(1,"unowned LSU tag");
            if(owner_instr[tag][6:0]==3) begin
                if(have_load[tag] && load_addr[tag]!==dut.memory_queue.addr[i]) $fatal(1,"load address changed");
                have_load[tag]=1; load_addr[tag]=dut.memory_queue.addr[i];
            end
        end
    end

    task automatic dump_state;
        integer fd;
        fd=open_out("actual.regs");
        foreach(dut.registers[i]) $fdisplay(fd,"%08x",dut.registers[i]);
        $fclose(fd);
        fd=open_out("actual.mem");
        foreach(dut.memory.ram[i]) for(int b=0;b<4;b++) $fdisplay(fd,"%02x",dut.memory.ram[i][8*b+:8]);
        $fclose(fd);
    endtask

    always @(negedge clk) if(!reset) begin : observe
        int width,fd;
        width=0; cycles++;
        if($isunknown({dut.retire_valid,dut.retire_we,dut.mem_we,dut.fault_stop}) || dut.registers[0]!==0)
            $fatal(1,"unknown control or x0 violation");
        for(int i=0;i<4;i++) begin
            if(dut.retire_valid[i]) begin
                logic [5:0] tag;
                logic [31:0] pc,w,npc,value;
                int bytes,offset;
                string rd,rv,sa,sd,ss,la;
                tag=dut.retire_tag[i]; pc=entry[i][40:9]; w=owner_instr[tag];
                npc=entry[i][2]?entry[i][72:41]:pc+4;
                if($isunknown({pc,w,npc,tag}) || width!=i || tag !== ((sampled_head+i)%`ROB_SIZE) ||
                   !owned[tag] || w!==rom[pc>>2] || pc!==successor)
                    $fatal(1,"retire mismatch cycle=%d pc=%h tag=%d expected successor=%h",cycles,pc,tag,successor);
                width++; successor=npc;
                rd="-"; rv="-"; sa="-"; sd="-"; ss="-"; la="-";
                if(w[11:7]==0 && w[6:0] inside {7'h33,7'h13,7'h03,7'h37,7'h17,7'h6f,7'h67})
                    writes_x0_suppressed++;
                if(dut.retire_we[i]) begin
                    if(dut.retire_rd[i]===0 || $isunknown({dut.retire_rd[i],dut.retire_data[i]})) $fatal(1,"invalid register write");
                    rd=$sformatf("%0d",dut.retire_rd[i]); rv=$sformatf("%08x",dut.retire_data[i]);
                end
                if(dut.mem_we[i] !== (w[6:0]==7'h23)) $fatal(1,"store enable disagrees with instruction");
                if(!entry[i][142] || entry[i][0] || (entry[i][2] && !entry[i][6]))
                    $fatal(1,"retired invalid, faulting or unresolved entry");
                if(dut.mem_we[i] && completions[tag]!==4'b1100)
                    $fatal(1,"store retired without both packets");
                if(!entry[i][2] && !dut.mem_we[i] && !completions[tag][`CDB_NORMAL])
                    $fatal(1,"retired before writeback tag=%d",tag);
                if(dut.mem_we[i]) begin
                    if($isunknown({dut.mem_w_addr[i],dut.mem_w_mask[i]})) $fatal(1,"unknown store address/mask");
                    bytes=1<<w[14:12]; offset=dut.mem_w_addr[i][1:0];
                    store_offsets[offset]++;
                    if(dut.mem_w_mask[i] !== (((1<<bytes)-1)<<offset) || (offset%bytes)!=0)
                        $fatal(1,"invalid store mask");
                    value=(dut.mem_w_data[i]>>(8*offset)) & (32'hffffffff>>(32-8*bytes));
                    if($isunknown(value)) $fatal(1,"unknown store data");
                    sa=$sformatf("%08x",dut.mem_w_addr[i]); sd=$sformatf("%08x",value); ss=$sformatf("%0d",bytes);
                end
                if(w[6:0]==3) begin
                    if(!have_load[tag] || $isunknown(load_addr[tag])) $fatal(1,"missing load address");
                    load_offsets[load_addr[tag][1:0]]++;
                    la=$sformatf("%08x",load_addr[tag]);
                end
                $fdisplay(trace_fd,"%0d,%08x,%08x,%s,%s,%s,%s,%s,%s,%08x",count,pc,w,rd,rv,sa,sd,ss,la,npc);
                $fdisplay(meta_fd,"%0d,%0d,%0d,%0d",count,cycles,i,tag);
`ifdef ISS_DPI
                if(!rv_commit(model,pc,w,npc,dut.retire_we[i]?dut.retire_rd[i]:0,
                              dut.retire_data[i] ^ (corrupt_dpi && count==2 ? 32'd1 : 32'd0),
                              dut.mem_we[i]?bytes:0,dut.mem_we[i]?dut.mem_w_addr[i]:load_addr[tag],value,w[6:0]==3))
                    $fatal(1,"DPI mismatch seq=%d pc=%h cycle=%d",count,pc,cycles);
`endif
                count++; owned[tag]=0;
            end else if(dut.retire_we[i] || dut.mem_we[i]) $fatal(1,"stray write");
        end
        histogram[width]++;
        idle=width?0:idle+1;
        if(dut.redirect_valid && dut.redirect_pc!==successor) $fatal(1,"redirect target mismatch");
        if(dut.fault_stop) begin
`ifdef ISS_DPI
            if(!rv_terminal(model,dut.fault_pc,dut.fault_cause)) $fatal(1,"DPI terminal mismatch");
            rv_destroy(model);
`endif
            if(dut.fault_pc!==stop_pc || dut.fault_pc!==successor || dut.fault_cause!==stop_cause)
                $fatal(1,"unexpected fault pc=%h cause=%d",dut.fault_pc,dut.fault_cause);
            fd=open_out("actual.json");
            $fdisplay(fd,"{\"reason\":\"MISALIGNED\",\"pc\":\"%08x\",\"instr\":\"%08x\",\"cause\":%0d,\"retired_count\":%0d}",stop_pc,rom[stop_pc>>2],stop_cause,count);
            $fclose(fd);
            @(posedge clk); #2;
            if({dut.retire_valid,dut.mem_we,dut.retire_we} !== 0) $fatal(1,"retirement past endpoint");
            dump_state(); write_coverage(); $fclose(trace_fd); $fclose(meta_fd);
            $display("RETIRE_WIDTH_HITS %0d %0d %0d %0d %0d",histogram[0],histogram[1],histogram[2],histogram[3],histogram[4]);
            $display("DUT_DONE count=%0d cycles=%0d IPC=%f",count,cycles,real'(count)/cycles); $finish;
        end
        if(idle>=limit || cycles>=total_limit) begin
            $display("dispatch=%b free=%d requests=%b grants=%b",dut.dispatch_fire,dut.retirement.free_counter,dut.request,dut.grant);
            foreach(dut.packets[s]) $display("source %0d packet %h",s,dut.packets[s]);
            foreach(dut.memory_queue.entries[q])
                $display("LSQ %0d state=%d tag=%d",q,dut.memory_queue.entries[q].state,dut.memory_queue.entries[q].tag);
            $fclose(trace_fd);
            $fclose(meta_fd);
            $fatal(1,"WATCHDOG cycle=%d count=%d head=%d unresolved=%b entry=%h",cycles,count,dut.head,
                   dut.retirement.ROB_reg[dut.head][2] && !dut.retirement.ROB_reg[dut.head][6],
                   dut.retirement.ROB_reg[dut.head]);
        end
    end
endmodule

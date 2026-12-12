// Included inside tb_ooo so observation stays outside synthesizable interfaces.
int unsigned waits[4], wins[4], full_cycles[6], forwarded, ram_reads, replays;
int unsigned unknown_store_waits, partial_waits, drain_waits, wraps;
bit previously_blocked[64];
bit issued[64];
bit [3:0] completions[64];
int unsigned generations[64];
logic [`CDB_W-1:0] accepted[4];
logic [3:0] accepted_valid;
logic [31:0] expected_regs[32], expected_ram[4096];
int unsigned writes_x0_suppressed, waw, overlapping_stores, load_offsets[4],store_offsets[4];

task automatic check_issue(input logic [`RS_W-1:0] packet, input logic ready);
    logic [5:0] tag;
    tag=packet[87:82];
    if(packet[88]) begin
        if(!owned[tag] || {packet[77],packet[38]}!==2'b11)
            $fatal(1,"unowned or unready issue tag=%d",tag);
        if(ready) begin
            if(issued[tag]) $fatal(1,"duplicate issue tag=%d generation=%d",tag,generations[tag]);
            issued[tag]=1;
        end
    end
endtask

// Called before recording this edge's dispatch. A stale completion cannot
// claim a newly allocated tag that has yet to issue.
task automatic check_transfers;
    foreach(dut.CDB[lane]) begin
        logic [5:0] tag;
        logic [1:0] kind;
        tag=dut.CDB[lane][`CDB_TAG];
        kind=dut.CDB[lane][`CDB_TYPE];
        if($isunknown(kind)) $fatal(1,"unknown CDB type");
        if(kind!=`CDB_IDLE) begin
            if($isunknown(dut.CDB[lane]) || !owned[tag] || !issued[tag] || completions[tag][kind])
                $fatal(1,"invalid completion tag=%d generation=%d",tag,generations[tag]);
            if((kind!=`CDB_NORMAL)!=(owner_instr[tag][6:0]==`OPC_STORE))
                $fatal(1,"packet type disagrees with owner tag=%d",tag);
            completions[tag][kind]=1;
        end
    end
    foreach(dut.issue_int[lane]) check_issue(dut.issue_int[lane],dut.int_ready[lane]);
    check_issue(dut.issue_mul,dut.mul_ready);
    foreach(dut.issue_lsu[lane]) begin
        if(dut.issue_lsu[lane][88] && !dut.memory_queue.issue_hit[lane])
            $fatal(1,"LSU issued without reservation");
        check_issue(dut.issue_lsu[lane],dut.memory_queue.issue_hit[lane]);
    end
endtask

// On this edge ARF and RAM consume the previous registered retire bundle.
// Check every touched location after nonblocking writes, including same-byte conflicts.
always @(posedge clk) if(reset) begin
    foreach(expected_regs[r]) expected_regs[r]=0;
    foreach(expected_ram[w]) expected_ram[w]=dut.memory.ram[w];
end else begin : commit_effects
    bit [31:0] written;
    int address[4];
    bit [3:0] masks[4];
    written=0;
    for(int lane=0;lane<4;lane++) begin
        if(dut.retire_we[lane]) begin
            if(written[dut.retire_rd[lane]]) waw++;
            written[dut.retire_rd[lane]]=1;
            expected_regs[dut.retire_rd[lane]]=dut.retire_data[lane];
        end
        address[lane]=dut.mem_w_addr[lane][13:2];
        masks[lane]=dut.mem_we[lane]?dut.mem_w_mask[lane]:0;
        if(dut.mem_we[lane]) begin
            for(int old=0;old<lane;old++)
                if(address[old]==address[lane] && |(masks[old]&masks[lane])) overlapping_stores++;
            for(int b=0;b<4;b++)
                if(masks[lane][b]) expected_ram[address[lane]][8*b+:8]=dut.mem_w_data[lane][8*b+:8];
        end
    end
    #1;
    foreach(expected_regs[r])
        if(expected_regs[r]!==dut.registers[r]) $fatal(1,"ARF commit mismatch x%0d",r);
    foreach(masks[r])
        if(masks[r] && expected_ram[address[r]]!==dut.memory.ram[address[r]])
            $fatal(1,"RAM commit mismatch word=%0d",address[r]);
end

always @(posedge clk) begin : check_bus
    if(reset || dut.redirect_valid) accepted_valid=0;
    else begin
        for(int lane=0;lane<4;lane++) begin
            if(dut.CDB[lane][`CDB_TYPE]!=`CDB_IDLE) begin
                int matches_found;
                matches_found=0;
                for(int s=0;s<4;s++)
                    if(accepted_valid[s] && dut.CDB[lane]===accepted[s]) begin
                        accepted_valid[s]=0;
                        matches_found++;
                    end
                if(matches_found!=1) $fatal(1,"duplicate or spurious CDB result lane=%d",lane);
            end
        end
        if(accepted_valid!==0) $fatal(1,"missing registered CDB result");
        accepted_valid=dut.grant;
        foreach(accepted[s]) accepted[s]=dut.packets[s];
    end
end

assert property (@(posedge clk) disable iff(reset || dut.redirect_valid)
                 dut.frontend_stall |=> $stable(dut.fetch_pc[0]))
    else $fatal(1,"stalled fetch advanced");
for(genvar s=0;s<4;s++) begin : source_check
    assert property (@(posedge clk) disable iff(reset || dut.redirect_valid)
                     dut.request[s] && !dut.grant[s] |=> dut.request[s] && $stable(dut.packets[s]))
        else $fatal(1,"denied packet changed source=%d",s);
    always @(posedge clk) if(!reset) begin
        if(dut.grant[s] && !dut.request[s]) $fatal(1,"grant without request");
        if(dut.request[s] && !dut.grant[s]) waits[s]++;
        if(dut.grant[s]) wins[s]++;
    end
end
always @(posedge clk) if(reset || dut.redirect_valid) begin
    foreach(previously_blocked[t]) previously_blocked[t]=0;
end else begin : memory_order
    int lq_used,sq_used;
    lq_used=0; sq_used=0;
    if(dut.retirement.free_counter>`ROB_SIZE) $fatal(1,"ROB capacity underflow");
    if(dut.rob_stall) full_cycles[0]++;
    if(!dut.stations.int_space) full_cycles[1]++;
    if(!dut.stations.mul_space) full_cycles[2]++;
    if(!dut.stations.lsu_space) full_cycles[3]++;
    for(int l=0;l<`LQ_SIZE;l++) begin
        int tag,load_age,best_age,best;
        bit unknown_addr,draining,partial_match,take_read,take_forward;
        if(dut.memory_queue.entries[l].state!=dut.memory_queue.FREE) lq_used++;
        if(dut.memory_queue.entries[l].state==dut.memory_queue.LOAD_WAIT) begin
            tag=dut.memory_queue.entries[l].tag;
            load_age=(tag+`ROB_SIZE-dut.head)%`ROB_SIZE;
            best_age=-1;best=-1;unknown_addr=0;draining=0;
            for(int s=`LQ_SIZE;s<`LQ_SIZE+`SQ_SIZE;s++) begin
                int store_age;
                store_age=(int'(dut.memory_queue.entries[s].tag)+`ROB_SIZE-dut.head)%`ROB_SIZE;
                if(dut.memory_queue.entries[s].state!=dut.memory_queue.FREE && store_age<load_age) begin
                    if(dut.memory_queue.entries[s].state inside {dut.memory_queue.RESERVED,dut.memory_queue.FAULT})
                        unknown_addr=1;
                    else if(store_age>best_age && dut.memory_queue.entries[s].addr[13:2]==dut.memory_queue.entries[l].addr[13:2] &&
                            |(dut.memory_queue.entries[s].mask & dut.memory_queue.entries[l].mask)) begin
                        best=s;best_age=store_age;
                    end
                end
            end
            foreach(dut.mem_w_addr[r])
                if(dut.mem_we[r] && dut.mem_w_addr[r][13:2]==dut.memory_queue.entries[l].addr[13:2]) draining=1;
            partial_match=0;
            if(best>=0) partial_match=|(dut.memory_queue.entries[l].mask & ~dut.memory_queue.entries[best].mask);
            take_read=dut.read_valid && dut.memory_queue.read_slot==l;
            take_forward=dut.memory_queue.forward_valid && dut.memory_queue.forward_slot==l;
            if(unknown_addr) unknown_store_waits++;
            if(partial_match) partial_waits++;
            if(draining) drain_waits++;
            if(unknown_addr || partial_match || draining) previously_blocked[tag]=1;
            if(take_read || take_forward) begin
                if(unknown_addr || partial_match || draining || take_forward!=(best>=0))
                    $fatal(1,"unsafe LSQ selection tag=%d",tag);
                if(take_forward && dut.memory_queue.forward_word!==dut.memory_queue.entries[best].data)
                    $fatal(1,"wrong forwarding source tag=%d",tag);
                if(previously_blocked[tag]) replays++;
                previously_blocked[tag]=0;
                if(take_read) ram_reads++;
                if(take_forward) forwarded++;
            end
        end
    end
    for(int s=`LQ_SIZE;s<`LQ_SIZE+`SQ_SIZE;s++)
        if(dut.memory_queue.entries[s].state!=dut.memory_queue.FREE) sq_used++;
    if(lq_used==`LQ_SIZE) full_cycles[4]++;
    if(sq_used==`SQ_SIZE) full_cycles[5]++;
    if(dut.dispatch_fire) foreach(dut.renamed[d])
        if(dut.renamed[d][`UOP_VALID] && dut.renamed[d][`UOP_ROB_TAG]==`ROB_SIZE-1) wraps++;
end

task automatic write_coverage;
    int fd;
    fd=open_out("coverage.csv");
    $fdisplay(fd,"bin,hits");
    foreach(histogram[i]) $fdisplay(fd,"retire_width_%0d,%0d",i,histogram[i]);
    foreach(waits[i]) begin
        $fdisplay(fd,"source_%0d_denied,%0d",i,waits[i]);
        $fdisplay(fd,"source_%0d_granted,%0d",i,wins[i]);
    end
    foreach(full_cycles[i]) $fdisplay(fd,"capacity_%0d,%0d",i,full_cycles[i]);
    $fdisplay(fd,"forward,%0d",forwarded);
    $fdisplay(fd,"ram_read,%0d",ram_reads);
    $fdisplay(fd,"unknown_store_wait,%0d",unknown_store_waits);
    $fdisplay(fd,"partial_wait,%0d",partial_waits);
    $fdisplay(fd,"drain_wait,%0d",drain_waits);
    $fdisplay(fd,"replay,%0d",replays);
    $fdisplay(fd,"tag_wrap,%0d",wraps);
    $fdisplay(fd,"x0_suppressed,%0d",writes_x0_suppressed);
    $fdisplay(fd,"same_bundle_waw,%0d",waw);
    $fdisplay(fd,"overlapping_stores,%0d",overlapping_stores);
    foreach(load_offsets[i]) begin
        $fdisplay(fd,"load_offset_%0d,%0d",i,load_offsets[i]);
        $fdisplay(fd,"store_offset_%0d,%0d",i,store_offsets[i]);
    end
    $fclose(fd);
endtask

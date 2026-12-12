`include "ooo_defines.sv"

module lsq #(
    parameter int MEM_DEPTH = 4096
) (
    input logic clk, reset, flush,
    input logic [`ROB_TAG_W-1:0] rob_head,
    input logic dispatch_fire,
    input logic [`UOP_W-1:0] uops_in [0:`DISPATCH_WIDTH-1],
    output logic dispatch_ready,
    input logic [`RS_W-1:0] issue_lsu [0:`N_LSU-1],
    output logic [`N_LSU-1:0] issue_fault,
    output logic read_valid,
    output logic [31:0] read_addr,
    input logic [31:0] read_word,
    output logic [`CDB_W-1:0] cdb_out,
    input logic cdb_ready,
    input logic [`RETIRE_WIDTH-1:0] retire_valid,
    input logic [`ROB_TAG_W-1:0] retire_tag [0:`RETIRE_WIDTH-1],
    input logic [`RETIRE_WIDTH-1:0] mem_we,
    input logic [31:0] mem_w_addr [0:`RETIRE_WIDTH-1]
);
    localparam int FIRST_STORE = `LQ_SIZE;
    localparam int DEPTH = `LQ_SIZE + `SQ_SIZE;
    localparam int WORD_BITS = $clog2(MEM_DEPTH);
    typedef logic [$clog2(DEPTH)-1:0] index_t;
    typedef logic [`ROB_TAG_W-1:0] tag_t;
    typedef enum logic [3:0] {FREE, RESERVED, LOAD_WAIT, READ_PENDING,
                              LOAD_RESULT, STORE_ADDR, STORE_DATA, DONE, FAULT} state_t;
    typedef struct packed {
        state_t state;
        tag_t tag;
        logic [3:0] op;
        logic [31:0] imm, addr, data;
        logic [3:0] mask;
    } entry_t;
    entry_t entries [DEPTH];

    function automatic tag_t age(input tag_t tag);
        return (tag - rob_head) & (`ROB_SIZE-1);
    endfunction

    function automatic logic same_word(input logic [31:0] a, b);
        return a[WORD_BITS+1:2] == b[WORD_BITS+1:2];
    endfunction

    logic [`DISPATCH_WIDTH-1:0] alloc;
    index_t slot [`DISPATCH_WIDTH];
    always_comb begin
        logic [DEPTH-1:0] available;
        for (int i = 0; i < DEPTH; i++) available[i] = entries[i].state == FREE;
        dispatch_ready = !reset && !flush;
        alloc = '0;
        for (int d = 0; d < `DISPATCH_WIDTH; d++) begin
            slot[d] = '0;
            if (uops_in[d][`UOP_VALID] && (uops_in[d][`UOP_IS_LOAD] || uops_in[d][`UOP_IS_STORE])) begin
                for (int i = 0; i < DEPTH; i++) begin
                    if (available[i] && !alloc[d] && ((i >= FIRST_STORE) == uops_in[d][`UOP_IS_STORE])) begin
                        slot[d] = index_t'(i);
                        alloc[d] = 1;
                        available[i] = 0;
                    end
                end
                if (!alloc[d]) dispatch_ready = 0;
            end
        end
    end

    index_t read_slot, pending_slot, forward_slot;
    logic pending_valid, forward_valid;
    logic [31:0] forward_word;

    always_comb begin
        read_valid = 0;
        read_slot = '0;
        forward_valid = 0;
        forward_slot = '0;
        forward_word = '0;
        for (int l = 0; l < FIRST_STORE; l++) begin
            logic blocked, overlap;
            index_t youngest;
            blocked = 0;
            overlap = 0;
            youngest = '0;
            for (int s = FIRST_STORE; s < DEPTH; s++) begin
                if (entries[s].state != FREE && age(entries[s].tag) < age(entries[l].tag)) begin
                    if (entries[s].state inside {RESERVED, FAULT}) blocked = 1;
                    else if (same_word(entries[s].addr, entries[l].addr) && |(entries[s].mask & entries[l].mask)) begin
                        if (!overlap || age(entries[s].tag) > age(entries[youngest].tag)) youngest = index_t'(s);
                        overlap = 1;
                    end
                end
            end
            for (int r = 0; r < `RETIRE_WIDTH; r++)
                if (mem_we[r] && same_word(mem_w_addr[r], entries[l].addr)) blocked = 1;

            if (!reset && !flush && entries[l].state == LOAD_WAIT && !blocked) begin
                if (!overlap) begin
                    if (!read_valid || age(entries[l].tag) < age(entries[read_slot].tag)) begin
                        read_valid = 1;
                        read_slot = index_t'(l);
                    end
                end else if ((entries[youngest].mask & entries[l].mask) == entries[l].mask) begin
                    if (!forward_valid || age(entries[l].tag) < age(entries[forward_slot].tag)) begin
                        forward_valid = 1;
                        forward_slot = index_t'(l);
                        forward_word = entries[youngest].data;
                    end
                end
            end
        end
        read_addr = read_valid ? entries[read_slot].addr : '0;
    end

    index_t issue_slot [`N_LSU];
    logic [`N_LSU-1:0] issue_hit;
    logic [31:0] addr [`N_LSU], aligned_data [`N_LSU], formatted [`N_LSU];
    logic [3:0] mask [`N_LSU];
    for (genvar g = 0; g < `N_LSU; g++) begin : lanes
        logic misaligned, illegal;
        always_comb begin
            issue_hit[g] = 0;
            issue_slot[g] = '0;
            for (int i = 0; i < DEPTH; i++) begin
                if (entries[i].state == RESERVED && entries[i].tag == issue_lsu[g][87:82]) begin
                    issue_slot[g] = index_t'(i);
                    issue_hit[g] = issue_lsu[g][88] && !reset && !flush;
                end
            end
        end
        assign issue_fault[g] = issue_hit[g] && (misaligned || illegal);
        wire [$clog2(DEPTH)-1:0] result_slot = g == 0 ? pending_slot : forward_slot;
        lsu datapath (
            .issue_op(entries[issue_slot[g]].op), .immediate(entries[issue_slot[g]].imm),
            .base_value(issue_lsu[g][70:39]), .store_value(issue_lsu[g][31:0]),
            .byte_addr(addr[g]), .store_data(aligned_data[g]), .byte_mask(mask[g]),
            .misaligned(misaligned), .illegal_op(illegal),
            .response_op(entries[result_slot].op), .response_offset(entries[result_slot].addr[1:0]),
            .response_word(g == 0 ? read_word : forward_word), .load_value(formatted[g])
        );
    end

    logic [`CDB_W-1:0] held_message, next_message;
    index_t message_slot;
    always_comb begin
        message_slot = '0;
        next_message = '0;
        for (int i = 0; i < DEPTH; i++) begin
            if (entries[i].state inside {LOAD_RESULT, STORE_ADDR, STORE_DATA}) begin
                if (next_message == '0 || age(entries[i].tag) < age(entries[message_slot].tag)) begin
                    message_slot = index_t'(i);
                    case (entries[i].state)
                        STORE_ADDR: next_message = {`CDB_STORE_ADDR, entries[i].tag, entries[i].addr};
                        STORE_DATA: next_message = {`CDB_STORE_DATA, entries[i].tag, entries[i].data};
                        default: next_message = {`CDB_NORMAL, entries[i].tag, entries[i].data};
                    endcase
                end
            end
        end
    end
    assign cdb_out = reset || flush ? '0 : held_message;

    always_ff @(posedge clk) begin
        if (reset || flush) begin
            for (int i = 0; i < DEPTH; i++) entries[i] <= '0;
            held_message <= '0;
            pending_valid <= 0;
            pending_slot <= '0;
        end else begin
            if (dispatch_fire && dispatch_ready)
                for (int d = 0; d < `DISPATCH_WIDTH; d++)
                    if (alloc[d]) begin
                        entries[slot[d]].state <= RESERVED;
                        entries[slot[d]].tag <= uops_in[d][`UOP_ROB_TAG];
                        entries[slot[d]].imm <= uops_in[d][`UOP_IMM];
                        entries[slot[d]].op <= uops_in[d][`UOP_ALU_OP];
                    end

            for (int g = 0; g < `N_LSU; g++)
                if (issue_hit[g]) begin
                    entries[issue_slot[g]].addr <= addr[g];
                    entries[issue_slot[g]].mask <= mask[g];
                    entries[issue_slot[g]].data <= aligned_data[g];
                    if (issue_fault[g]) entries[issue_slot[g]].state <= FAULT;
                    else if (issue_slot[g] >= FIRST_STORE) entries[issue_slot[g]].state <= STORE_ADDR;
                    else entries[issue_slot[g]].state <= LOAD_WAIT;
                end

            pending_valid <= read_valid;
            if (read_valid) begin
                pending_slot <= read_slot;
                entries[read_slot].state <= READ_PENDING;
            end
            if (pending_valid) begin
                entries[pending_slot].data <= formatted[0];
                entries[pending_slot].state <= LOAD_RESULT;
            end
            if (forward_valid) begin
                entries[forward_slot].data <= formatted[1];
                entries[forward_slot].state <= LOAD_RESULT;
            end
            if (held_message == '0 || cdb_ready) begin
                held_message <= next_message;
                if (next_message != '0) begin
                    if (entries[message_slot].state == STORE_ADDR) entries[message_slot].state <= STORE_DATA;
                    else entries[message_slot].state <= DONE;
                end
            end
            for (int r = 0; r < `RETIRE_WIDTH; r++)
                if (retire_valid[r])
                    for (int i = 0; i < DEPTH; i++)
                        if (entries[i].state == DONE && entries[i].tag == retire_tag[r])
                            entries[i].state <= FREE;
        end
    end
endmodule

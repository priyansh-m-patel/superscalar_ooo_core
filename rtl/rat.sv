`include "ooo_defines.sv"

module rat (
    input clk, reset, flush, dispatch_fire,
    input [`ROB_TAG_W-1:0] recovery_head,
    input [`UOP_W-1:0] uops_in [`DISPATCH_WIDTH],
    input [`CDB_W-1:0] CDB_in [`N_CDB],
    input [31:0] arf_regs [32],
    output logic [`UOP_W-1:0] uops_out [`DISPATCH_WIDTH],
    output logic [63:0] value_out [`DISPATCH_WIDTH]
);
    typedef struct packed {
        logic ready;
        logic [`ROB_TAG_W-1:0] tag;
        logic [31:0] value;
    } mapping_t;
    mapping_t mappings [32];
    logic [`ROB_TAG_W-1:0] tail, next_tail;
    always_comb begin
        mapping_t src1, src2;
        next_tail = tail;
        foreach (uops_in[d]) begin
            src1 = mappings[uops_in[d][`UOP_RS1]];
            src2 = mappings[uops_in[d][`UOP_RS2]];
            for (int older = 0; older < d; older++) begin
                if (uops_in[older][`UOP_VALID] && uops_in[older][`UOP_USES_RD] && uops_in[older][`UOP_RD] != 0) begin
                    if (uops_in[older][`UOP_RD] == uops_in[d][`UOP_RS1])
                        src1 = {1'b0, uops_out[older][`UOP_ROB_TAG], 32'b0};
                    if (uops_in[older][`UOP_RD] == uops_in[d][`UOP_RS2])
                        src2 = {1'b0, uops_out[older][`UOP_ROB_TAG], 32'b0};
                end
            end
            uops_out[d] = uops_in[d];
            uops_out[d][`UOP_ROB_TAG] = next_tail;
            uops_out[d][`UOP_Q1_VALID] = !src1.ready;
            uops_out[d][`UOP_Q1_TAG] = src1.tag;
            uops_out[d][`UOP_Q2_VALID] = !src2.ready;
            uops_out[d][`UOP_Q2_TAG] = src2.tag;
            value_out[d] = {src2.value, src1.value};
            if (uops_in[d][`UOP_VALID]) next_tail = (next_tail + 1) % `ROB_SIZE;
        end
    end

    always_ff @(posedge clk) begin
        if (reset || flush) begin
            tail <= reset ? '0 : recovery_head;
            foreach (mappings[r]) mappings[r] <= {1'b1, {`ROB_TAG_W{1'b0}}, reset ? 32'b0 : arf_regs[r]};
        end else begin
            foreach (CDB_in[k])
                foreach (mappings[r])
                    if (!mappings[r].ready && CDB_in[k][`CDB_TYPE] == `CDB_NORMAL &&
                        mappings[r].tag == CDB_in[k][`CDB_TAG]) begin
                        mappings[r].ready <= 1;
                        mappings[r].value <= CDB_in[k][`CDB_VALUE];
                    end
            if (dispatch_fire) begin
                tail <= next_tail;
                foreach (uops_in[d])
                    if (uops_in[d][`UOP_VALID] && uops_in[d][`UOP_USES_RD] && uops_in[d][`UOP_RD] != 0)
                        mappings[uops_in[d][`UOP_RD]] <= {1'b0, uops_out[d][`UOP_ROB_TAG], 32'b0};
            end
        end
    end
endmodule

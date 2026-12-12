`include "ooo_defines.sv"

module rs (
    input clk, reset, flush, dispatch_fire,
    input [`UOP_W-1:0] uops_in [`DISPATCH_WIDTH],
    input [63:0] value_in [`DISPATCH_WIDTH],
    input [`ROB_TAG_W-1:0] head_in,
    input [`CDB_W-1:0] CDB_in [`N_CDB],
    input [1:0] int_ready,
    input mul_ready,
    output dispatch_ready,
    output wire [`RS_W-1:0] issue_int [2],
    output wire [`RS_W-1:0] issue_mul,
    output wire [`RS_W-1:0] issue_lsu [2]
);
    logic [`RS_W-1:0] incoming [`DISPATCH_WIDTH];
    logic [`DISPATCH_WIDTH-1:0] want_int, want_mul, want_lsu;
    for (genvar d = 0; d < `DISPATCH_WIDTH; d++) begin
        wire [`UOP_W-1:0] u = uops_in[d];
        always_comb begin
            incoming[d] = {u[`UOP_VALID], u[`UOP_ROB_TAG], u[`UOP_ALU_OP],
                !u[`UOP_Q1_VALID], u[`UOP_Q1_TAG], value_in[d][31:0],
                !u[`UOP_Q2_VALID], u[`UOP_Q2_TAG], value_in[d][63:32]};
            if (!u[`UOP_USES_RS2])
                incoming[d][38:0] = {1'b1, 6'b0, u[`UOP_IMM]};
            if (u[`UOP_FU_TYPE] == `FU_ALU) begin
                if (u[`UOP_IS_BRANCH]) begin
                    incoming[d][81:78] = `ALU_ADD;
                    incoming[d][77:0] = {1'b1, 6'b0, u[`UOP_PC], 1'b1, 6'b0, 32'd4};
                end else if (u[`UOP_ALU_OP] == `ALU_AUIPC)
                    incoming[d][77:39] = {1'b1, 6'b0, u[`UOP_PC]};
                else if (u[`UOP_ALU_OP] == `ALU_LUI)
                    incoming[d][77:39] = {1'b1, 38'b0};
            end
        end
        assign want_int[d] = u[`UOP_VALID] && u[`UOP_FU_TYPE] == `FU_ALU &&
                              (!u[`UOP_IS_BRANCH] || u[`UOP_USES_RD]);
        assign want_mul[d] = u[`UOP_VALID] && u[`UOP_FU_TYPE] == `FU_MUL;
        assign want_lsu[d] = u[`UOP_VALID] && u[`UOP_FU_TYPE] == `FU_LSU;
    end
    wire int_space, mul_space, lsu_space;
    wire [`RS_W-1:0] mul_lane [1];
    assign issue_mul = mul_lane[0];
    assign dispatch_ready = int_space && mul_space && lsu_space && !reset && !flush;
    rs_bank #(.DEPTH(`RS_INT_SIZE), .WIDTH(2)) integers (
        .*, .want(want_int), .space(int_space), .ready(int_ready), .issue(issue_int));
    rs_bank #(.DEPTH(`RS_MUL_SIZE), .WIDTH(1)) multiplies (
        .*, .want(want_mul), .space(mul_space), .ready(mul_ready), .issue(mul_lane));
    rs_bank #(.DEPTH(`RS_LSU_SIZE), .WIDTH(2)) memory_ops (
        .*, .want(want_lsu), .space(lsu_space), .ready(2'b11), .issue(issue_lsu));
endmodule

module rs_bank #(parameter int DEPTH = 16, WIDTH = 2) (
    input logic clk, reset, flush, dispatch_fire,
    input logic [`DISPATCH_WIDTH-1:0] want,
    input logic [`RS_W-1:0] incoming [`DISPATCH_WIDTH],
    input logic [`ROB_TAG_W-1:0] head_in,
    input logic [`CDB_W-1:0] CDB_in [`N_CDB],
    input logic [WIDTH-1:0] ready,
    output logic space,
    output logic [`RS_W-1:0] issue [WIDTH]
);
    typedef logic [`RS_W-1:0] entry_t;
    entry_t entries [DEPTH];
    int allocation [`DISPATCH_WIDTH], selected [WIDTH];

    function automatic entry_t wake(input entry_t e, input logic [`CDB_W-1:0] bus [`N_CDB]);
        entry_t result;
        result = e;
        foreach (bus[k]) begin
            if (bus[k][`CDB_TYPE] == `CDB_NORMAL) begin
                if (!e[77] && e[76:71] == bus[k][`CDB_TAG]) begin
                    result[77] = 1;
                    result[70:39] = bus[k][`CDB_VALUE];
                end
                if (!e[38] && e[37:32] == bus[k][`CDB_TAG]) begin
                    result[38] = 1;
                    result[31:0] = bus[k][`CDB_VALUE];
                end
            end
        end
        return result;
    endfunction

    always_comb begin
        logic [DEPTH-1:0] free_slot;
        foreach (entries[i]) free_slot[i] = !entries[i][88];
        space = 1;
        foreach (allocation[d]) begin
            allocation[d] = -1;
            if (want[d]) begin
                foreach (entries[i])
                    if (free_slot[i] && allocation[d] < 0) begin
                        allocation[d] = i;
                        free_slot[i] = 0;
                    end
                if (allocation[d] < 0) space = 0;
            end
        end
    end

    always_comb begin
        logic [DEPTH-1:0] eligible;
        logic [`ROB_TAG_W-1:0] best_age, age;
        foreach (entries[i]) eligible[i] = entries[i][88] && entries[i][77] && entries[i][38];
        foreach (selected[lane]) begin
            selected[lane] = -1;
            best_age = '1;
            foreach (entries[i]) begin
                age = (entries[i][87:82] - head_in) & (`ROB_SIZE-1);
                if ((!issue[lane][88] || ready[lane]) && eligible[i] &&
                    (selected[lane] < 0 || age < best_age)) begin
                    selected[lane] = i;
                    best_age = age;
                end
            end
            if (selected[lane] >= 0) eligible[selected[lane]] = 0;
        end
    end

    always_ff @(posedge clk) begin
        if (reset || flush) begin
            foreach (entries[i]) entries[i] <= '0;
            foreach (issue[lane]) issue[lane] <= '0;
        end else begin
            foreach (entries[i])
                if (entries[i][88]) entries[i] <= wake(entries[i], CDB_in);
            foreach (issue[lane]) begin
                if (selected[lane] >= 0) begin
                    issue[lane] <= entries[selected[lane]];
                    entries[selected[lane]] <= '0;
                end else if (ready[lane]) issue[lane] <= '0;
            end
            foreach (allocation[d])
                if (dispatch_fire && want[d] && allocation[d] >= 0)
                    entries[allocation[d]] <= wake(incoming[d], CDB_in);
        end
    end
endmodule

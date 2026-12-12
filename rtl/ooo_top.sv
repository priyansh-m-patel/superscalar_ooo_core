`include "ooo_defines.sv"

module ooo_top #(
    parameter int CDB_LANES = `N_CDB,
    parameter int MEM_DEPTH = 4096
) (
    input wire clk, reset,
    output wire [`RETIRE_WIDTH-1:0] retire_valid, retire_we, mem_we,
    output wire [`ROB_TAG_W-1:0] retire_tag [`RETIRE_WIDTH],
    output wire [4:0] retire_rd [`RETIRE_WIDTH],
    output wire [31:0] retire_data [`RETIRE_WIDTH],
    output wire [31:0] mem_w_addr [`RETIRE_WIDTH], mem_w_data [`RETIRE_WIDTH],
    output wire [3:0] mem_w_mask [`RETIRE_WIDTH],
    output wire redirect_valid, fault_stop,
    output wire [31:0] redirect_pc, fault_pc, fault_cause
);
    wire [31:0] fetch_pc [`FETCH_WIDTH], fetch_instr [`FETCH_WIDTH];
    wire fetch_valid [`FETCH_WIDTH];
    wire [`UOP_W-1:0] uops_in [`DISPATCH_WIDTH];
    wire [`CDB_W-1:0] CDB [`N_CDB];
    wire [31:0] read_addr, read_word;
    wire read_valid, dispatch_ready;
    wire [`N_LSU-1:0] issue_fault;
    wire [`ROB_TAG_W-1:0] fault_tag [`N_LSU];
    wire [`DISPATCH_WIDTH-1:0] decoded_valid;
    for (genvar lane = 0; lane < `DISPATCH_WIDTH; lane++) begin
        assign decoded_valid[lane] = uops_in[lane][`UOP_VALID];
    end
    wire dispatch_valid = |decoded_valid;

    wire [`CDB_W-1:0] active_bus [CDB_LANES];
    for (genvar k = 0; k < `N_CDB; k++) begin
        if (k < CDB_LANES) assign CDB[k] = active_bus[k];
        else assign CDB[k] = '0;
    end
    if (CDB_LANES < 1 || CDB_LANES > `N_CDB)
        initial $fatal(1, "CDB_LANES must fit the consumer ports");

    wire [`ROB_TAG_W-1:0] head;
    wire rob_stall, rs_space, lsq_space;
    assign dispatch_ready = !reset && !redirect_valid && !fault_stop && !rob_stall && rs_space && lsq_space;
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
    wire [1:0] int_ready;
    rs stations (.clk, .reset, .flush(redirect_valid), .dispatch_fire, .dispatch_ready(rs_space),
        .head_in(head), .CDB_in(CDB), .uops_in(renamed), .value_in(operands),
        .int_ready, .mul_ready, .issue_int, .issue_mul, .issue_lsu);
    for (genvar g = 0; g < 2; g++) begin : integer_lanes
        wire [`ROB_TAG_W-1:0] tag;
        wire [31:0] value;
        alu execute (.issue_int(issue_int[g]), .ROB_tag(tag), .Value(value));
        logic [`CDB_W-1:0] result;
        assign request[g] = result[`CDB_TYPE] != `CDB_IDLE;
        assign packets[g] = result;
        assign int_ready[g] = !request[g] || grant[g];
        always_ff @(posedge clk) begin
            if (reset || redirect_valid) result <= '0;
            else if (int_ready[g])
                result <= issue_int[g][88] ? {`CDB_NORMAL, tag, value} : '0;
        end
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
    rob retirement (.clk, .reset, .dispatch_fire, .uops_in(renamed), .CDB_in(CDB),
        .branch_valid(1'b0), .branch_tag(6'd0), .branch_next_pc(32'd0),
        .issue_fault, .fault_tag, .fault_stop, .fault_pc, .fault_cause, .head_out(head), .stall(rob_stall),
        .retire_valid, .retire_tag, .retire_we, .retire_rd, .retire_data,
        .mem_we, .mem_w_addr, .mem_w_data, .mem_w_mask, .redirect_valid, .redirect_pc);

    wire frontend_stall = fault_stop || (dispatch_valid && !dispatch_ready);
    fetch_unit fetch (.clk, .reset, .stall(frontend_stall || !fetch_valid[0]), .redirect_valid, .redirect_pc,
        .fetch_pc, .fetch_instr, .fetch_valid);
    logic [31:0] decode_pc [`FETCH_WIDTH], decode_instr [`FETCH_WIDTH];
    logic decode_valid [`FETCH_WIDTH];
    for (genvar lane = 0; lane < `FETCH_WIDTH; lane++) begin : fetch_registers
        always_ff @(posedge clk) begin
            if (reset || redirect_valid) begin
                decode_pc[lane] <= '0;
                decode_instr[lane] <= `OPC_NOP;
                decode_valid[lane] <= 0;
            end else if (!frontend_stall) begin
                decode_pc[lane] <= fetch_pc[lane];
                decode_instr[lane] <= fetch_instr[lane];
                decode_valid[lane] <= fetch_valid[lane];
            end
        end
    end
    decode_stage decode (.clk, .reset, .flush(redirect_valid), .stall(frontend_stall),
        .fetch_pc(decode_pc), .fetch_instr(decode_instr), .fetch_valid(decode_valid),
        .uop_bundle(uops_in));

    for (genvar lane = 0; lane < `N_LSU; lane++) begin : fault_tags
        assign fault_tag[lane] = issue_lsu[lane][87:82];
    end
    mem #(.MEM_DEPTH(MEM_DEPTH)) memory (.clk, .reset, .read_valid, .read_addr, .read_word,
        .mem_we, .mem_w_addr, .mem_w_data, .mem_w_mask);
endmodule

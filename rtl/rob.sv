`include "ooo_defines.sv"

module rob (
    input clk, reset, dispatch_fire,
    input [`N_LSU-1:0] issue_fault,
    input [`ROB_TAG_W-1:0] fault_tag [`N_LSU],
    output wire fault_stop,
    output wire [31:0] fault_pc, fault_cause,
    input branch_valid,
    input [`ROB_TAG_W-1:0] branch_tag,
    input [`PC_W-1:0] branch_next_pc,
    output reg [`RETIRE_WIDTH-1:0] retire_valid,
    output reg [`ROB_TAG_W-1:0] retire_tag [0:`RETIRE_WIDTH-1],
    output reg [3:0] mem_w_mask [0:`RETIRE_WIDTH-1],
    input [`UOP_W-1:0] uops_in [0:`DISPATCH_WIDTH-1],
    input [`CDB_W-1:0] CDB_in [0:`N_CDB-1],
    output [`ROB_TAG_W-1:0] head_out,
    output reg [`RETIRE_WIDTH-1:0] retire_we,
    output reg [4:0] retire_rd [0:`RETIRE_WIDTH-1],
    output reg [31:0] retire_data [0:`RETIRE_WIDTH-1],
    output reg [`RETIRE_WIDTH-1:0] mem_we,
    output reg [31:0] mem_w_addr [0:`RETIRE_WIDTH-1],
    output reg [31:0] mem_w_data [0:`RETIRE_WIDTH-1],
    output reg redirect_valid,
    output reg [`PC_W-1:0] redirect_pc,
    output reg stall
);

    function automatic logic lane_can_retire(input [`ROB_W-1:0] e);
        lane_can_retire = e[142] && !e[0] && ((!e[4] && !e[2] && e[8]) || (e[4] && e[7] && e[6]) || (e[2] && e[6] && (!e[5] || e[8])));
    endfunction

    initial if (`ROB_SIZE < `DISPATCH_WIDTH || `ROB_SIZE > (1 << `ROB_TAG_W) ||
                (`ROB_SIZE & (`ROB_SIZE-1)) != 0)
        $fatal(1,"ROB depth must be a power of two fitting the tag and dispatch width");

    reg [`ROB_TAG_W-1:0] head;

    assign head_out = head;

    reg [`ROB_TAG_W:0] free_counter;

    reg [`ROB_W-1:0] ROB_reg [0:`ROB_SIZE-1];

    reg [3:0] store_byte_mask [0:`ROB_SIZE-1];
    assign fault_stop = !reset && ROB_reg[head][142] && ROB_reg[head][0];
    assign fault_pc = fault_stop ? ROB_reg[head][40:9] : 32'd0;
    assign fault_cause = fault_stop ? (ROB_reg[head][4] ? 32'd6 : 32'd4) : 32'd0;
    assign stall = (free_counter < 6'd4) ? 1 : 0;

    always @(posedge clk) begin
        integer i,k,j,retire_count,allocated;
        reg [`ROB_TAG_W-1:0] ridx [0:`RETIRE_WIDTH-1];
        reg lane_rdy [0:`RETIRE_WIDTH-1];
        reg [31:0] fallthrough_pc [0:`RETIRE_WIDTH-1];
        reg mispredict [0:`RETIRE_WIDTH-1];

        if (reset || redirect_valid) begin
            if (reset) head <= '0;
            free_counter <= `ROB_SIZE;
            retire_valid <= '0;
            mem_we <= '0;
            retire_we <= '0;
            redirect_valid <= 1'b0;
            for (i = 0; i < `ROB_SIZE; i++) ROB_reg[i] <= '0;
        end else begin
            allocated = 0;
            for (i = 0; i < `DISPATCH_WIDTH; i++) begin
                if (dispatch_fire && !stall && uops_in[i][`UOP_VALID]) begin
                    ROB_reg[uops_in[i][`UOP_ROB_TAG]] <= {1'b1,uops_in[i][`UOP_RD],96'b0,uops_in[i][`UOP_PC],
                        3'b0,uops_in[i][`UOP_USES_RD],uops_in[i][`UOP_IS_STORE],uops_in[i][`UOP_IS_LOAD],
                        uops_in[i][`UOP_IS_BRANCH],2'b0};
                    if (uops_in[i][`UOP_IS_STORE]) begin
                        case (uops_in[i][`UOP_ALU_OP])
                            `LSU_SB: store_byte_mask[uops_in[i][`UOP_ROB_TAG]] <= 4'b0001;
                            `LSU_SH: store_byte_mask[uops_in[i][`UOP_ROB_TAG]] <= 4'b0011;
                            `LSU_SW: store_byte_mask[uops_in[i][`UOP_ROB_TAG]] <= 4'b1111;
                            default: store_byte_mask[uops_in[i][`UOP_ROB_TAG]] <= '0;
                        endcase
                    end
                    allocated++;
                end
            end

            for (int lane = 0; lane < `N_LSU; lane++) begin
                if (issue_fault[lane] && ROB_reg[fault_tag[lane]][142] &&
                    (ROB_reg[fault_tag[lane]][4] || ROB_reg[fault_tag[lane]][3]))
                    ROB_reg[fault_tag[lane]][0] <= 1'b1;
            end

            if (branch_valid && ROB_reg[branch_tag][142] && ROB_reg[branch_tag][2]) begin
                ROB_reg[branch_tag][72:41] <= branch_next_pc;
                ROB_reg[branch_tag][6] <= 1'b1;
            end

            for (k = 0; k < `N_CDB; k++) begin
                reg [`ROB_TAG_W-1:0] tag;
                tag = CDB_in[k][`CDB_TAG];
                if (ROB_reg[tag][142]) begin
                    case (CDB_in[k][`CDB_TYPE])
                        `CDB_NORMAL: if (!ROB_reg[tag][4]) begin
                            ROB_reg[tag][136:105] <= CDB_in[k][`CDB_VALUE];
                            ROB_reg[tag][8] <= 1'b1;
                        end
                        `CDB_STORE_ADDR: if (ROB_reg[tag][4]) begin
                            ROB_reg[tag][104:73] <= CDB_in[k][`CDB_VALUE];
                            ROB_reg[tag][7] <= 1'b1;
                        end
                        `CDB_STORE_DATA: if (ROB_reg[tag][4]) begin
                            ROB_reg[tag][72:41] <= CDB_in[k][`CDB_VALUE];
                            ROB_reg[tag][6] <= 1'b1;
                        end
                        default: ;
                    endcase
                end
            end

            for (j = 0; j < `RETIRE_WIDTH; j = j + 1) begin
                ridx[j] = (head + j) % `ROB_SIZE;
                lane_rdy[j] = lane_can_retire(ROB_reg[ridx[j]]);
                fallthrough_pc[j] = ROB_reg[ridx[j]][40:9] + 32'd4;
                mispredict[j] = ROB_reg[ridx[j]][2] && (ROB_reg[ridx[j]][72:41] != fallthrough_pc[j]);
            end

            retire_count = 0;
            if (lane_rdy[0]) begin
                retire_count = 1;
                if (!mispredict[0] && lane_rdy[1]) begin
                    retire_count = 2;
                    if (!mispredict[1] && lane_rdy[2]) begin
                        retire_count = 3;
                        if (!mispredict[2] && lane_rdy[3]) retire_count = 4;
                    end
                end
            end

            redirect_valid <= 1'b0;
            for (j = 0; j < `RETIRE_WIDTH; j = j + 1) begin
                retire_valid[j] <= j < retire_count;
                retire_tag[j] <= ridx[j];
                if (j < retire_count) begin
                    retire_we[j] <= ROB_reg[ridx[j]][5];
                    retire_rd[j] <= ROB_reg[ridx[j]][141:137];
                    retire_data[j] <= ROB_reg[ridx[j]][136:105];

                    mem_we[j] <= ROB_reg[ridx[j]][4];
                    mem_w_addr[j] <= ROB_reg[ridx[j]][104:73];
                    mem_w_data[j] <= ROB_reg[ridx[j]][72:41];
                    mem_w_mask[j] <= store_byte_mask[ridx[j]] << ROB_reg[ridx[j]][74:73];

                    if (mispredict[j]) begin
                        redirect_valid <= 1'b1;
                        redirect_pc <= ROB_reg[ridx[j]][72:41];
                    end

                    ROB_reg[ridx[j]] <= `ROB_W'b0;
                end
                else begin
                    retire_we[j] <= 1'b0;
                    mem_we[j] <= 1'b0;
                end
            end

            head <= (head + retire_count) % `ROB_SIZE;
            free_counter <= free_counter - allocated + retire_count;
        end
    end

endmodule

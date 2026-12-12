`include "ooo_defines.sv"

module alu (
    input wire [`RS_W-1:0] issue_int,
    output wire [`ROB_TAG_W-1:0] ROB_tag,
    output reg [`DATA_W-1:0] Value
);

    assign ROB_tag = issue_int[87:82];
    wire [3:0] opcode = issue_int[81:78];
    wire [`DATA_W-1:0] A = issue_int[70:39];
    wire [`DATA_W-1:0] B = issue_int[31:0];

    always @(*) begin
        case (opcode)
            `ALU_ADD: Value = A + B;
            `ALU_SUB: Value = A - B;
            `ALU_AND: Value = A & B;
            `ALU_OR: Value = A | B;
            `ALU_XOR: Value = A ^ B;
            `ALU_SLL: Value = A << B[4:0];
            `ALU_SRL: Value = A >> B[4:0];
            `ALU_SRA: Value = $signed(A) >>> B[4:0];
            `ALU_SLT: Value = ($signed(A) < $signed(B)) ? 32'b1 : 32'b0;
            `ALU_SLTU: Value = (A < B) ? 32'b1 : 32'b0;
            `ALU_LUI: Value = B;
            `ALU_AUIPC: Value = A + B;
            default: Value = 32'b0;
        endcase
    end

endmodule

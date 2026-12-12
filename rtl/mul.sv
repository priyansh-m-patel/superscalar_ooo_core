`include "ooo_defines.sv"

module mul (
    input clk, reset, flush,
    input in_valid, out_ready,
    input [`ROB_TAG_W-1:0] in_tag,
    output wire in_ready, out_valid,
    output reg [`ROB_TAG_W-1:0] out_tag,
    input [31:0] A, B,
    input [3:0] opcode,
    output reg [31:0] Y
);

    logic signed [32:0] a_ext_r, b_ext_r;
    logic [3:0] operand_opcode_r;
    logic signed [65:0] prod_r;
    logic [3:0] product_opcode_r;

    logic [2:0] valid_pipe;
    logic [`ROB_TAG_W-1:0] operand_tag, product_tag;
    assign out_valid = valid_pipe[2] && !reset && !flush;
    assign in_ready = !reset && !flush && (!valid_pipe[2] || out_ready);
    always_ff @(posedge clk) begin
        if (reset || flush) valid_pipe <= '0;
        else if (in_ready) begin
            valid_pipe <= {valid_pipe[1:0], in_valid};
            operand_tag <= in_tag;
            product_tag <= operand_tag;
            out_tag <= product_tag;
        end
    end

    always_ff @(posedge clk) if (in_ready) begin
        a_ext_r <= {(opcode != `ALU_MULHU) && A[31], A};
        b_ext_r <= {(opcode != `ALU_MULHU && opcode != `ALU_MULHSU) && B[31], B};
        operand_opcode_r <= opcode;
    end

    always_ff @(posedge clk) if (in_ready) begin
        prod_r <= a_ext_r * b_ext_r;
        product_opcode_r <= operand_opcode_r;
    end

    always_ff @(posedge clk) if (in_ready) begin
        case (product_opcode_r)
            `ALU_MUL: Y <= prod_r[31:0];
            `ALU_MULH, `ALU_MULHSU, `ALU_MULHU: Y <= prod_r[63:32];
            default: Y <= 32'b0;
        endcase
    end

endmodule

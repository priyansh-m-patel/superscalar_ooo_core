`include "ooo_defines.sv"

module lsu (
    input logic [3:0] issue_op,
    input logic [31:0] base_value, immediate, store_value,
    output logic [31:0] byte_addr, store_data,
    output logic [3:0] byte_mask,
    output logic misaligned, illegal_op,
    input logic [3:0] response_op,
    input logic [1:0] response_offset,
    input logic [31:0] response_word,
    output logic [31:0] load_value
);
    logic [31:0] shifted_word;

    assign byte_addr = base_value + immediate;
    assign shifted_word = response_word >> {response_offset, 3'b000};

    always_comb begin
        byte_mask = 4'b0000;
        misaligned = 1'b0;
        illegal_op = 1'b0;
        case (issue_op)
            `LSU_LB, `LSU_LBU, `LSU_SB:
                byte_mask = 4'b0001 << byte_addr[1:0];
            `LSU_LH, `LSU_LHU, `LSU_SH: begin
                misaligned = byte_addr[0];
                if (!misaligned) byte_mask = 4'b0011 << byte_addr[1:0];
            end
            `LSU_LW, `LSU_SW: begin
                misaligned = |byte_addr[1:0];
                if (!misaligned) byte_mask = 4'b1111;
            end
            default: illegal_op = 1'b1;
        endcase
    end

    assign store_data = store_value << {byte_addr[1:0], 3'b000};

    always_comb begin
        case (response_op)
            `LSU_LB: load_value = {{24{shifted_word[7]}}, shifted_word[7:0]};
            `LSU_LBU: load_value = {24'b0, shifted_word[7:0]};
            `LSU_LH: load_value = {{16{shifted_word[15]}}, shifted_word[15:0]};
            `LSU_LHU: load_value = {16'b0, shifted_word[15:0]};
            `LSU_LW: load_value = response_word;
            default: load_value = 32'b0;
        endcase
    end
endmodule

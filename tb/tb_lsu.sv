`timescale 1ns/1ps
`include "ooo_defines.sv"

module tb_lsu;
    logic [3:0] issue_op, response_op, byte_mask;
    logic [31:0] base_value, immediate, store_value, byte_addr, store_data;
    logic misaligned, illegal_op;
    logic [1:0] response_offset;
    logic [31:0] response_word, load_value;

    lsu dut (.*);

    initial begin
        int size_bytes;
        logic [3:0] expected_mask;
        logic expected_misaligned;
        logic [31:0] expected_addr;
        logic [15:0] half_value;
        logic [7:0] byte_value;
        logic [31:0] expected_load;

        base_value = 32'd2;
        store_value = 32'hFEDC_BA98;
        response_word = 32'h80FF_7F01;
        for (int op = 0; op < 16; op++) begin
            case (op)
                `LSU_LB, `LSU_LBU, `LSU_SB: size_bytes = 1;
                `LSU_LH, `LSU_LHU, `LSU_SH: size_bytes = 2;
                `LSU_LW, `LSU_SW: size_bytes = 4;
                default: size_bytes = 0;
            endcase
            for (int lane = 0; lane < 4; lane++) begin
                issue_op = op;
                immediate = lane - 6;
                expected_addr = 32'hFFFF_FFFC + lane;
                expected_misaligned = 0;
                if (size_bytes > 0) expected_misaligned = (lane % size_bytes != 0);
                expected_mask = 0;
                for (int b = 0; b < 4; b++)
                    expected_mask[b] = !expected_misaligned && b >= lane && b < lane + size_bytes;
                #1;
                if (byte_addr !== expected_addr || byte_mask !== expected_mask ||
                    misaligned !== expected_misaligned || illegal_op !== (size_bytes == 0))
                    $fatal(1, "Issue failed op=%0d lane=%0d", op, lane);
                if (op inside {`LSU_SB, `LSU_SH, `LSU_SW})
                    for (int b = lane; b < 4; b++)
                        if (expected_mask[b] && store_data[b*8 +: 8] !== store_value[(b-lane)*8 +: 8])
                            $fatal(1, "Store data failed op=%0d lane=%0d byte=%0d", op, lane, b);
            end
        end

        // Hold a different issue operation while checking returning loads.
        issue_op = `LSU_SW;
        immediate = 2;
        for (int lane = 0; lane < 4; lane++) begin
            response_offset = lane;
            byte_value = response_word[lane*8 +: 8];
            half_value = response_word[(lane/2)*16 +: 16];
            for (int op = 0; op <= `LSU_LHU; op++) begin
                response_op = op;
                case (op)
                    `LSU_LB:  expected_load = $signed(byte_value);
                    `LSU_LBU: expected_load = byte_value;
                    `LSU_LH:  expected_load = $signed(half_value);
                    `LSU_LHU: expected_load = half_value;
                    `LSU_LW:  expected_load = response_word;
                endcase
                if ((op inside {`LSU_LH, `LSU_LHU}) && lane % 2) continue;
                if (op == `LSU_LW && lane != 0) continue;
                #1;
                if (load_value !== expected_load)
                    $fatal(1, "Load failed op=%0d lane=%0d got=%h expected=%h",
                           op, lane, load_value, expected_load);
            end
        end
        $display("PASS tb_lsu");
        $finish;
    end
endmodule

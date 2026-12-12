`include "ooo_defines.sv"

module arf (
    input clk, reset,
    input [3:0] we,
    input [31:0] w_data [0:`RETIRE_WIDTH-1],
    input [4:0] w_addr [0:`RETIRE_WIDTH-1],
    input [4:0] r_addr0, r_addr1,
    output [31:0] r_data0, r_data1,
    output [31:0] all_regs [0:31]
);
    reg [31:0] regs [0:31];
    integer i, p;

    always @(posedge clk) begin
        if (reset) begin
            for (i=0;i<32;i=i+1) regs[i] <= 32'b0;
        end else begin
            for (p = 0; p < 4; p = p + 1)
                if (we[p] && w_addr[p] != 5'd0) regs[w_addr[p]] <= w_data[p];
        end
    end

    assign r_data0 = (r_addr0 == 5'd0) ? 32'b0 : regs[r_addr0];
    assign r_data1 = (r_addr1 == 5'd0) ? 32'b0 : regs[r_addr1];
    assign all_regs = regs;
endmodule
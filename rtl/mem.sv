`include "ooo_defines.sv"

module mem #(
    parameter MEM_DEPTH = 4096
) (
    input clk, reset,
    input read_valid,
    input [31:0] read_addr,
    output reg [31:0] read_word,

    input [`RETIRE_WIDTH-1:0] mem_we,
    input [31:0] mem_w_addr [0:`RETIRE_WIDTH-1],
    input [31:0] mem_w_data [0:`RETIRE_WIDTH-1],
    input [3:0] mem_w_mask [0:`RETIRE_WIDTH-1]
);
    localparam IDX_W = $clog2(MEM_DEPTH);

    reg [31:0] ram [0:MEM_DEPTH-1];
    integer p;

    always @(posedge clk) begin
        if (reset) begin
            read_word <= 32'b0;
        end
        else begin
            for (p = 0; p < `RETIRE_WIDTH; p = p + 1) begin
                for (int b = 0; b < 4; b++) begin
                    if (mem_we[p] && mem_w_mask[p][b])
                        ram[mem_w_addr[p][IDX_W+1:2]][8*b +: 8] <= mem_w_data[p][8*b +: 8];
                end
            end
            if (read_valid)
                read_word <= ram[read_addr[IDX_W+1:2]];
        end
    end
endmodule

`include "ooo_defines.sv"

module decode_stage (
    input wire clk, reset, flush, stall,
    input wire [`PC_W-1:0] fetch_pc [0:`FETCH_WIDTH-1],
    input wire [`INSTR_W-1:0] fetch_instr [0:`FETCH_WIDTH-1],
    input wire fetch_valid [0:`FETCH_WIDTH-1],
    output logic [`UOP_W-1:0] uop_bundle [0:`FETCH_WIDTH-1]
  );

  	genvar i;
  	generate
    for (i = 0; i < `FETCH_WIDTH; i = i + 1) begin : dec
        wire [`UOP_W-1:0] decoded;
      	decoder u_dec (
            .instr (fetch_instr[i]),
            .pc (fetch_pc[i]),
            .valid_in (fetch_valid[i]),
            .uop_out (decoded)
        );
        always_ff @(posedge clk) begin
            if (reset || flush) uop_bundle[i] <= '0;
            else if (!stall) uop_bundle[i] <= decoded;
        end
    end
    endgenerate

endmodule

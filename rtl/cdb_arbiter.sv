`include "ooo_defines.sv"

module cdb_arbiter #(
    parameter int SOURCES = `N_CDB_SOURCES,
    parameter int LANES = `N_CDB
) (
    input logic clk, reset, flush,
    input logic [SOURCES-1:0] request,
    input logic [`CDB_W-1:0] packet [SOURCES],
    output logic [SOURCES-1:0] grant,
    output logic [`CDB_W-1:0] broadcast [LANES]
);
    logic [`CDB_W-1:0] selected [LANES];
    logic [`CDB_W-1:0] registered [LANES];

    for (genvar lane = 0; lane < LANES; lane++) begin : output_lane
        assign broadcast[lane] = reset || flush ? '0 : registered[lane];
        always_ff @(posedge clk) begin
            if (reset || flush) registered[lane] <= '0;
            else registered[lane] <= selected[lane];
        end
    end

    if (LANES >= SOURCES) begin : direct
        assign grant = reset || flush ? '0 : request;
        for (genvar i = 0; i < LANES; i++) begin
            if (i < SOURCES) assign selected[i] = grant[i] ? packet[i] : '0;
            else assign selected[i] = '0;
        end
    end else begin : round_robin
        localparam int PTR_W = $clog2(SOURCES);
        logic [PTR_W-1:0] first, next_first;
        always_comb begin
            int count, source;
            count = 0;
            grant = '0;
            next_first = first;
            foreach (selected[i]) selected[i] = '0;
            for (int offset = 0; offset < SOURCES; offset++) begin
                source = (int'(unsigned'(first)) + offset) % SOURCES;
                if (!reset && !flush && count < LANES && request[source]) begin
                    selected[count] = packet[source];
                    grant[source] = 1'b1;
                    count++;
                    next_first = PTR_W'((source + 1) % SOURCES);
                end
            end
        end
        always_ff @(posedge clk)
            if (reset || flush) first <= '0;
            else first <= next_first;
    end
endmodule

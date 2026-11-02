`timescale 1ns/1ps
`default_nettype none

// One clock of read latency. No reset on the ROM or its output register.
module mnist_sync_rom #(
    parameter WIDTH = 16,
    parameter DEPTH = 256,
    parameter ADDR_BITS = 8,
    parameter FILE = "input_lut.mem",
    parameter STYLE = "auto"
) (
    input wire clk,
    input wire en,
    input wire [ADDR_BITS-1:0] addr,
    output reg signed [WIDTH-1:0] q
);
    (* rom_style = STYLE *) reg signed [WIDTH-1:0] mem [0:DEPTH-1];
`ifndef SYNTHESIS
    integer descriptor;
`endif
    initial begin
`ifndef SYNTHESIS
        descriptor = $fopen(FILE, "r");
        if (descriptor == 0) $fatal(1, "Cannot open parameter ROM: %s", FILE);
        $fclose(descriptor);
`endif
        $readmemh(FILE, mem, 0, DEPTH-1);
    end
    always @(posedge clk)
        if (en) q <= mem[addr];
endmodule

`default_nettype wire

`timescale 1ns/1ps
`default_nettype none
// Accept one byte on valid && ready. Hold each start/data/stop bit for CPB clocks.
module uart_tx #(parameter integer CLKS_PER_BIT = 868) (
    input wire clk, input wire rst, input wire [7:0] data, input wire valid,
    output wire ready, output wire tx
);
    reg busy;
    reg [9:0] shift;
    reg [3:0] bit_index;
    reg [31:0] counter;
    assign ready = !rst && !busy;
    assign tx = busy ? shift[0] : 1'b1;
    always @(posedge clk) begin
        if (rst) begin busy<=0; shift<=10'h3ff; bit_index<=0; counter<=0; end
        else if (!busy) begin
            if (valid) begin
                shift<={1'b1,data,1'b0}; busy<=1; bit_index<=0; counter<=0;
            end
        end else if (counter == CLKS_PER_BIT-1) begin
            counter<=0; shift<={1'b1,shift[9:1]};
            if (bit_index==9) busy<=0;
            else bit_index<=bit_index+1'b1;
        end else counter<=counter+1;
    end
`ifndef SYNTHESIS
    initial if (CLKS_PER_BIT < 4) $fatal(1,"UART needs CLKS_PER_BIT >= 4");
`endif
endmodule
`default_nettype wire

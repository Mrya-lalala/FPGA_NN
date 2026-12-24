`timescale 1ns/1ps
`default_nettype none
// 8N1 receiver. Sample each bit in its center after a two-flop synchronizer.
module uart_rx #(parameter integer CLKS_PER_BIT = 868) (
    input wire clk, input wire rst, input wire rx,
    output reg [7:0] data, output reg valid, output reg framing_error
);
    localparam [2:0] IDLE=0, START=1, DATA=2, STOP=3, RECOVER=4;
    (* ASYNC_REG = "TRUE" *) reg rx_meta = 1'b1;
    (* ASYNC_REG = "TRUE" *) reg rx_sync = 1'b1;
    reg [2:0] state, bit_index;
    reg [31:0] counter;
    reg [7:0] shift;
    always @(posedge clk) begin
        if (rst) begin rx_meta<=1'b1; rx_sync<=1'b1; end
        else begin rx_meta<=rx; rx_sync<=rx_meta; end
    end
    always @(posedge clk) begin
        if (rst) begin
            state<=IDLE; counter<=0; bit_index<=0; shift<=0;
            data<=0; valid<=0; framing_error<=0;
        end else begin
            valid<=0; framing_error<=0;
            case (state)
                IDLE: begin
                    counter<=0;
                    if (!rx_sync) state<=START;
                end
                START: begin
                    if (counter == CLKS_PER_BIT/2-1) begin
                        counter<=0;
                        if (!rx_sync) begin state<=DATA; bit_index<=0; end
                        else state<=IDLE;
                    end else counter<=counter+1;
                end
                DATA: begin
                    if (counter == CLKS_PER_BIT-1) begin
                        counter<=0; shift[bit_index]<=rx_sync;
                        if (bit_index==7) state<=STOP;
                        else bit_index<=bit_index+1'b1;
                    end else counter<=counter+1;
                end
                STOP: begin
                    if (counter == CLKS_PER_BIT-1) begin
                        counter<=0;
                        if (rx_sync) begin data<=shift; valid<=1; state<=IDLE; end
                        else begin framing_error<=1; state<=RECOVER; end
                    end else counter<=counter+1;
                end
                RECOVER: if (rx_sync) state<=IDLE;
                default: state<=IDLE;
            endcase
        end
    end
`ifndef SYNTHESIS
    initial if (CLKS_PER_BIT < 4) $fatal(1,"UART needs CLKS_PER_BIT >= 4");
`endif
endmodule
`default_nettype wire

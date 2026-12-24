`timescale 1ns/1ps
`default_nettype none
module basys3_top #(
    parameter integer CLOCK_HZ = 100000000,
    parameter integer BAUD_RATE = 115200,
    parameter integer RX_TIMEOUT_CYCLES = CLOCK_HZ/4
) (
    input wire clk, input wire btnC, input wire uart_rx_in,
    output wire uart_tx_out, output wire [7:0] led,
    output reg [6:0] seg, output wire [3:0] an, output wire dp
);
    localparam integer CLKS_PER_BIT = (CLOCK_HZ + BAUD_RATE/2)/BAUD_RATE;
    // FPGA register INIT values supply power-on reset; button C is synchronized.
    (* ASYNC_REG = "TRUE" *) reg reset_meta = 1'b1;
    (* ASYNC_REG = "TRUE" *) reg reset_sync = 1'b1;
    always @(posedge clk) begin reset_meta<=btnC; reset_sync<=reset_meta; end
    wire rst = reset_sync;
    wire [7:0] rx_data, tx_data;
    wire rx_valid, rx_error, tx_valid, tx_ready;
    wire core_busy, receiving, result_valid, error_latched;
    wire [3:0] digit;
    uart_rx #(.CLKS_PER_BIT(CLKS_PER_BIT)) receiver
        (.clk(clk), .rst(rst), .rx(uart_rx_in), .data(rx_data), .valid(rx_valid), .framing_error(rx_error));
    uart_tx #(.CLKS_PER_BIT(CLKS_PER_BIT)) transmitter
        (.clk(clk), .rst(rst), .data(tx_data), .valid(tx_valid), .ready(tx_ready), .tx(uart_tx_out));
    mnist_uart #(.RX_TIMEOUT_CYCLES(RX_TIMEOUT_CYCLES)) bridge
        (.clk(clk), .rst(rst), .rx_data(rx_data), .rx_valid(rx_valid), .rx_error(rx_error),
         .tx_data(tx_data), .tx_valid(tx_valid), .tx_ready(tx_ready), .core_busy(core_busy),
         .receiving(receiving), .result_valid(result_valid), .error_latched(error_latched), .digit(digit));
    assign led = {digit,error_latched,result_valid,receiving,core_busy};
    assign an = 4'b1110; // Only the rightmost digit is enabled; no scan clock needed.
    assign dp = 1'b1;
    always @* begin
        if (!result_valid) seg=7'b1111111;
        else case (digit) // active-low gfedcba
            0: seg=7'b1000000; 1: seg=7'b1111001; 2: seg=7'b0100100;
            3: seg=7'b0110000; 4: seg=7'b0011001; 5: seg=7'b0010010;
            6: seg=7'b0000010; 7: seg=7'b1111000; 8: seg=7'b0000000;
            9: seg=7'b0010000; default: seg=7'b1111111;
        endcase
    end
endmodule
`default_nettype wire

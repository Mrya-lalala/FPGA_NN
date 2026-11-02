`timescale 1ns/1ps
`default_nettype none

// Consume scores in ascending index order, beginning at zero.
module mnist_argmax (
    input wire clk,
    input wire rst,
    input wire clear,
    input wire valid,
    input wire [3:0] index,
    input wire signed [47:0] score,
    output reg [3:0] best_digit,
    output reg signed [47:0] best_score
);
    always @(posedge clk) begin
        if (rst || clear) begin
            best_digit <= 4'd0;
            best_score <= 48'sd0;
        end else if (valid) begin
            if ((index == 4'd0) || (score > best_score)) begin
                best_digit <= index;
                best_score <= score;
            end
        end
    end
endmodule

`default_nettype wire

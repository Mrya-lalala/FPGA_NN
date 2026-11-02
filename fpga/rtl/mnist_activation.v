`timescale 1ns/1ps
`default_nettype none

module mnist_activation (
    input wire signed [47:0] accumulator,
    output wire signed [15:0] hidden
);
    // Widen before rounding so even a maximum positive 48-bit input is safe.
    wire signed [48:0] rounded = {accumulator[47], accumulator} + 49'sd524288;
    wire signed [48:0] shifted = rounded >>> 20;
    assign hidden = accumulator[47] ? 16'sd0 :
                    (shifted > 49'sd32767) ? 16'sd32767 : shifted[15:0];
endmodule

`default_nettype wire

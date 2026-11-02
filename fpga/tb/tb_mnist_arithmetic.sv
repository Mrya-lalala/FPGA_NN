`timescale 1ns/1ps
`default_nettype none

module tb_mnist_arithmetic;
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg signed [47:0] accumulator;
    wire signed [15:0] hidden;
    mnist_activation activation (.accumulator(accumulator), .hidden(hidden));
    reg rst = 1'b1, clear = 1'b0, valid = 1'b0;
    reg [3:0] index = 4'd0;
    reg signed [47:0] score = 48'sd0;
    wire [3:0] best_digit;
    wire signed [47:0] best_score;
    integer checks = 0;
    mnist_argmax argmax (.clk(clk), .rst(rst), .clear(clear), .valid(valid),
        .index(index), .score(score), .best_digit(best_digit), .best_score(best_score));

    task automatic check_activation(input reg signed [47:0] value, input reg signed [15:0] expected);
        begin
            accumulator = value;
            #1;
            if (hidden !== expected)
                $fatal(1, "Activation value=%0d expected=%0d got=%0d", value, expected, hidden);
            checks = checks + 1;
        end
    endtask

    task automatic push(input reg [3:0] digit, input reg signed [47:0] value,
                        input reg [3:0] expected_digit, input reg signed [47:0] expected_score);
        begin
            @(negedge clk); valid = 1'b1; index = digit; score = value;
            @(posedge clk); #1;
            if (best_digit !== expected_digit || best_score !== expected_score)
                $fatal(1, "Argmax input=%0d score=%0d expected digit=%0d score=%0d got digit=%0d score=%0d", digit, value, expected_digit, expected_score, best_digit, best_score);
            checks = checks + 1;
        end
    endtask

    initial begin
        // Independent constants cover negative, zero, both sides of half-LSB
        // boundaries, the narrowing boundary, and extreme 48-bit values.
        check_activation(48'sh800000000000, 16'sd0);
        check_activation(-48'sd1, 16'sd0);
        check_activation(48'sd0, 16'sd0);
        check_activation(48'sd524287, 16'sd0);
        check_activation(48'sd524288, 16'sd1);
        check_activation(48'sd1572863, 16'sd1);
        check_activation(48'sd1572864, 16'sd2);
        check_activation(48'sd34358165503, 16'sd32766);
        check_activation(48'sd34358165504, 16'sd32767);
        check_activation(48'sd34359738368, 16'sd32767);
        check_activation(48'sh7fffffffffff, 16'sd32767);
        @(posedge clk); #1;
        @(negedge clk); rst = 1'b0;
        push(4'd0, -48'sd10, 4'd0, -48'sd10);
        push(4'd1, -48'sd7, 4'd1, -48'sd7);
        push(4'd2, -48'sd7, 4'd1, -48'sd7);
        push(4'd3, -48'sd20, 4'd1, -48'sd7);
        push(4'd4, 48'sh800000000000, 4'd1, -48'sd7);
        @(negedge clk); valid = 1'b0; clear = 1'b1;
        @(posedge clk); #1;
        @(negedge clk); clear = 1'b0;
        push(4'd0, 48'sd5, 4'd0, 48'sd5);
        push(4'd1, 48'sd5, 4'd0, 48'sd5);
        push(4'd2, 48'sh7fffffffffff, 4'd2, 48'sh7fffffffffff);
        push(4'd3, 48'sh7fffffffffff, 4'd2, 48'sh7fffffffffff);
        @(negedge clk); valid = 1'b0;
        @(posedge clk); #1;
        if (best_digit !== 4'd2) $fatal(1, "Argmax changed without valid");
        $display("PASS tb_mnist_arithmetic: %0d directed checks", checks);
        $finish;
    end
    initial begin #10000; $fatal(1, "Arithmetic watchdog expired"); end
endmodule

`default_nettype wire

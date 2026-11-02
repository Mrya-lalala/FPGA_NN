`timescale 1ns/1ps
`default_nettype none

module mnist_core (
    input wire clk,
    input wire rst,
    input wire [7:0] pixel_data,
    input wire pixel_valid,
    output wire pixel_ready,
    output wire image_ready,
    input wire start,
    output wire busy,
    output reg done,
    output reg [3:0] predicted_digit
);
    localparam [2:0] IDLE = 3'd0, BIAS_READ = 3'd1, BIAS_LOAD = 3'd2,
                     RUN = 3'd3, DRAIN = 3'd4, COMMIT = 3'd5, RESULT = 3'd6;
    reg [2:0] state;
    reg layer;
    reg [5:0] neuron;
    reg [9:0] input_index;
    reg [14:0] weight_address;
    reg [9:0] pixels_received;
    reg load_pending;
    reg [9:0] load_address;
    reg mem_valid, mem_last, product_valid, product_last;
    reg signed [31:0] product;
    reg signed [47:0] accumulator;

    (* ram_style = "block" *) reg signed [15:0] image_mem [0:783];
    (* ram_style = "distributed" *) reg signed [15:0] hidden_mem [0:31];
    reg signed [15:0] image_q, hidden_q;
    wire signed [15:0] input_lut_q, weight1_q, weight2_q;
    wire signed [47:0] bias1_q, bias2_q;

    assign busy = !rst && (state != IDLE);
    assign pixel_ready = !rst && (state == IDLE) && (pixels_received < 10'd784);
    assign image_ready = !rst && (state == IDLE) &&
                         (pixels_received == 10'd784) && !load_pending;
    wire pixel_fire = pixel_valid && pixel_ready;
    wire accept_start = start && image_ready;
    wire issue = !rst && (state == RUN);
    wire issue_last = layer ? (input_index == 10'd31) : (input_index == 10'd783);
    wire read_bias = !rst && (state == BIAS_READ);

    mnist_sync_rom lut_rom (.clk(clk), .en(pixel_fire), .addr(pixel_data), .q(input_lut_q));
    mnist_sync_rom #(.DEPTH(25088), .ADDR_BITS(15), .FILE("fc1_weights.mem"), .STYLE("block"))
        weight1_rom (.clk(clk), .en(issue && !layer), .addr(weight_address), .q(weight1_q));
    mnist_sync_rom #(.DEPTH(320), .ADDR_BITS(9), .FILE("fc2_weights.mem"), .STYLE("block"))
        weight2_rom (.clk(clk), .en(issue && layer), .addr(weight_address[8:0]), .q(weight2_q));
    mnist_sync_rom #(.WIDTH(48), .DEPTH(32), .ADDR_BITS(5), .FILE("fc1_biases.mem"))
        bias1_rom (.clk(clk), .en(read_bias && !layer), .addr(neuron[4:0]), .q(bias1_q));
    mnist_sync_rom #(.WIDTH(48), .DEPTH(10), .ADDR_BITS(4), .FILE("fc2_biases.mem"))
        bias2_rom (.clk(clk), .en(read_bias && layer), .addr(neuron[3:0]), .q(bias2_q));

    wire signed [15:0] operand = layer ? hidden_q : image_q;
    wire signed [15:0] weight = layer ? weight2_q : weight1_q;
    wire signed [47:0] extended_product = {{16{product[31]}}, product};
    wire signed [15:0] hidden_value;
    mnist_activation activation (.accumulator(accumulator), .hidden(hidden_value));

    // These narrow internal commit signals are also the simulation observation points.
    wire hidden_commit = !rst && (state == COMMIT) && !layer;
    wire score_commit = !rst && (state == COMMIT) && layer;
    wire [3:0] best_digit;
    wire signed [47:0] best_score;
    mnist_argmax argmax (.clk(clk), .rst(rst), .clear(accept_start),
        .valid(score_commit), .index(neuron[3:0]), .score(accumulator),
        .best_digit(best_digit), .best_score(best_score));

    // Memory data and product registers intentionally have no reset. Their valid
    // bits are reset, and every used location is overwritten before it is read.
    always @(posedge clk) begin
        if (!rst && load_pending) image_mem[load_address] <= input_lut_q;
        if (issue && !layer) image_q <= image_mem[input_index];
        if (issue && layer) hidden_q <= hidden_mem[input_index[4:0]];
        if (hidden_commit) hidden_mem[neuron[4:0]] <= hidden_value;
        if (!rst && mem_valid) product <= operand * weight;
    end

    always @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            layer <= 1'b0;
            neuron <= 6'd0;
            input_index <= 10'd0;
            weight_address <= 15'd0;
            pixels_received <= 10'd0;
            load_pending <= 1'b0;
            load_address <= 10'd0;
            mem_valid <= 1'b0;
            mem_last <= 1'b0;
            product_valid <= 1'b0;
            product_last <= 1'b0;
            accumulator <= 48'sd0;
            done <= 1'b0;
            predicted_digit <= 4'd0;
        end else begin
            done <= 1'b0;
            load_pending <= pixel_fire;
            if (pixel_fire) begin
                load_address <= pixels_received;
                pixels_received <= pixels_received + 10'd1;
            end
            mem_valid <= issue;
            mem_last <= issue && issue_last;
            product_valid <= mem_valid;
            product_last <= mem_last;
            case (state)
                IDLE: if (accept_start) begin
                    pixels_received <= 10'd0;
                    layer <= 1'b0;
                    neuron <= 6'd0;
                    input_index <= 10'd0;
                    weight_address <= 15'd0;
                    state <= BIAS_READ;
                end
                BIAS_READ: state <= BIAS_LOAD;
                BIAS_LOAD: begin
                    accumulator <= layer ? bias2_q : bias1_q;
                    input_index <= 10'd0;
                    state <= RUN;
                end
                RUN: begin
                    weight_address <= weight_address + 15'd1;
                    if (issue_last) state <= DRAIN;
                    else input_index <= input_index + 10'd1;
                end
                DRAIN: begin end
                COMMIT: begin
                    if (!layer && (neuron == 6'd31)) begin
                        layer <= 1'b1;
                        neuron <= 6'd0;
                        weight_address <= 15'd0;
                        state <= BIAS_READ;
                    end else if (layer && (neuron == 6'd9)) begin
                        state <= RESULT;
                    end else begin
                        neuron <= neuron + 6'd1;
                        state <= BIAS_READ;
                    end
                end
                RESULT: begin
                    predicted_digit <= best_digit;
                    done <= 1'b1;
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
            if (product_valid && ((state == RUN) || (state == DRAIN))) begin
                accumulator <= accumulator + extended_product;
                if (product_last) state <= COMMIT;
            end
        end
    end
endmodule

`default_nettype wire

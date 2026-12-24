`timescale 1ns/1ps
`default_nettype none
// One framed image transaction at a time. See fpga/BOARD_QUICKSTART.md.
module mnist_uart #(parameter integer RX_TIMEOUT_CYCLES = 25000000) (
    input wire clk, input wire rst,
    input wire [7:0] rx_data, input wire rx_valid, input wire rx_error,
    output reg [7:0] tx_data, output wire tx_valid, input wire tx_ready,
    output wire core_busy, output wire receiving,
    output reg result_valid, output reg error_latched, output reg [3:0] digit
);
    localparam [3:0] SYNC1=0, SYNC2=1, PIXELS=2, CHECK_LO=3, CHECK_HI=4,
                     WAIT_IMAGE=5, RUN=6, REPLY=7, WAIT_TX=8;
    reg [3:0] state;
    reg [9:0] pixel_count;
    reg [15:0] checksum;
    reg [7:0] checksum_low, response_status, response_value;
    reg [1:0] response_index;
    reg [31:0] timeout_count;
    reg soft_reset, core_start;
    wire core_pixel_ready, core_image_ready, core_done;
    wire [3:0] core_digit;
    wire core_reset = rst || soft_reset;
    wire core_pixel_valid = (state==PIXELS) && rx_valid && !rx_error && !core_reset;
    assign receiving = (state==SYNC2 || state==PIXELS || state==CHECK_LO || state==CHECK_HI);
    assign tx_valid = !rst && (state==REPLY);
    always @* begin
        case (response_index)
            0: tx_data=8'h5a;
            1: tx_data=8'ha5;
            2: tx_data=response_status;
            default: tx_data=response_value;
        endcase
    end
    mnist_core core (.clk(clk), .rst(core_reset), .pixel_data(rx_data),
        .pixel_valid(core_pixel_valid), .pixel_ready(core_pixel_ready),
        .image_ready(core_image_ready), .start(core_start), .busy(core_busy),
        .done(core_done), .predicted_digit(core_digit));

    // An abort discards the partially loaded image before accepting another one.
    task abort_frame;
        input [7:0] code;
        begin
            soft_reset<=1; error_latched<=1; response_status<=code;
            response_value<=0; response_index<=0; state<=REPLY;
        end
    endtask

    always @(posedge clk) begin
        if (rst) begin
            state<=SYNC1; pixel_count<=0; checksum<=0; checksum_low<=0;
            response_status<=0; response_value<=0; response_index<=0;
            timeout_count<=0; soft_reset<=0; core_start<=0;
            result_valid<=0; error_latched<=0; digit<=0;
        end else begin
            soft_reset<=0; core_start<=0;
            if (!receiving || rx_valid || rx_error) timeout_count<=0;
            else timeout_count<=timeout_count+1;
            if (receiving && rx_error) abort_frame(8'd3);
            else if (receiving && !rx_valid && timeout_count==RX_TIMEOUT_CYCLES-1)
                abort_frame(8'd2);
            else case (state)
                SYNC1: if (rx_valid && rx_data==8'ha5) state<=SYNC2;
                SYNC2: if (rx_valid) begin
                    if (rx_data==8'h5a) begin
                        soft_reset<=1; pixel_count<=0; checksum<=0; state<=PIXELS;
                    end else if (rx_data!=8'ha5) state<=SYNC1;
                end
                PIXELS: if (rx_valid) begin
                    if (!core_pixel_ready) abort_frame(8'd4);
                    else begin
                        checksum<=checksum+{8'd0,rx_data};
                        if (pixel_count==783) state<=CHECK_LO;
                        else pixel_count<=pixel_count+1'b1;
                    end
                end
                CHECK_LO: if (rx_valid) begin checksum_low<=rx_data; state<=CHECK_HI; end
                CHECK_HI: if (rx_valid) begin
                    if ({rx_data,checksum_low}!=checksum) abort_frame(8'd1);
                    else state<=WAIT_IMAGE;
                end
                WAIT_IMAGE: if (core_image_ready) begin core_start<=1; state<=RUN; end
                RUN: if (core_done) begin
                    digit<=core_digit; result_valid<=1; error_latched<=0;
                    response_status<=0; response_value<={4'd0,core_digit};
                    response_index<=0; state<=REPLY;
                end
                REPLY: if (tx_ready) begin
                    if (response_index==3) state<=WAIT_TX;
                    else response_index<=response_index+1'b1;
                end
                WAIT_TX: if (tx_ready) state<=SYNC1;
                default: begin soft_reset<=1; state<=SYNC1; end
            endcase
        end
    end
`ifndef SYNTHESIS
    initial if (RX_TIMEOUT_CYCLES < 2) $fatal(1,"RX timeout must be >= 2 clocks");
`endif
endmodule
`default_nettype wire

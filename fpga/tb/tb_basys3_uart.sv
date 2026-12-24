`timescale 1ns/1ps
module tb_basys3_uart;
    localparam integer CPB = 16;
    localparam integer TIMEOUT = 4000;
    reg clk=0;
    always #5 clk=~clk;
    reg btnC=1, uart_rx_in=1;
    wire uart_tx_out, dp;
    wire [7:0] led;
    wire [6:0] seg;
    wire [3:0] an;
    reg [7:0] pixels [0:18031];
    reg [3:0] predictions [0:22];
    reg [7:0] replies [0:63];
    integer reply_count=0, completed=0, starts=0;
    basys3_top #(.CLOCK_HZ(100000000), .BAUD_RATE(6250000), .RX_TIMEOUT_CYCLES(TIMEOUT)) dut
        (.clk(clk), .btnC(btnC), .uart_rx_in(uart_rx_in), .uart_tx_out(uart_tx_out),
         .led(led), .seg(seg), .an(an), .dp(dp));

    always @(posedge clk) begin
        if (!dut.rst && dut.bridge.core_start) starts=starts+1;
        if (!dut.rst && dut.bridge.core_done) completed=completed+1;
    end

    initial begin : monitor
        reg [7:0] value;
        integer b;
        forever begin
            @(negedge uart_tx_out);
            repeat (CPB/2) @(posedge clk);
            if (uart_tx_out !== 0) $fatal(1, "Bad response start bit");
            for (b=0; b<8; b=b+1) begin
                repeat (CPB) @(posedge clk); value[b]=uart_tx_out;
            end
            repeat (CPB) @(posedge clk);
            if (uart_tx_out !== 1) $fatal(1, "Bad response stop bit");
            replies[reply_count]=value; reply_count=reply_count+1;
        end
    end

    task send_byte(input [7:0] value, input bit bad_stop);
        integer b;
        begin
            @(negedge clk); uart_rx_in=0;
            repeat (CPB) @(negedge clk);
            for (b=0; b<8; b=b+1) begin
                uart_rx_in=value[b]; repeat (CPB) @(negedge clk);
            end
            uart_rx_in=!bad_stop;
            repeat (CPB) @(negedge clk); uart_rx_in=1;
        end
    endtask

    task packet(input integer image, input bit corrupt);
        integer i;
        reg [15:0] checksum;
        begin
            checksum=0;
            send_byte(8'ha5,0); send_byte(8'h5a,0);
            for (i=0; i<784; i=i+1) begin
                send_byte(pixels[image*784+i],0);
                checksum=checksum+pixels[image*784+i];
                if (i==30) repeat (35) @(negedge clk);
            end
            send_byte(checksum[7:0] ^ {7'd0,corrupt},0);
            send_byte(checksum[15:8],0);
        end
    endtask

    task reply(input integer offset, input [7:0] status, input [7:0] value);
        integer cycles;
        begin
            cycles=0;
            while (reply_count < offset+4 && cycles<40000) begin
                @(negedge clk); cycles=cycles+1;
            end
            if (reply_count != offset+4 || replies[offset] !== 8'h5a ||
                replies[offset+1] !== 8'ha5 || replies[offset+2] !== status ||
                replies[offset+3] !== value)
                $fatal(1,"Reply mismatch offset=%0d count=%0d: %h %h %h %h", offset,
                       reply_count,replies[offset],replies[offset+1],replies[offset+2],replies[offset+3]);
            repeat (CPB*2) @(negedge clk);
        end
    endtask

    task reset_board;
        begin
            btnC=1; repeat (10) @(negedge clk);
            uart_rx_in=1; btnC=0; repeat (10) @(negedge clk);
        end
    endtask

    initial begin
        $readmemh("pixels.mem",pixels); $readmemh("predictions.mem",predictions);
        reset_board();
        if (seg !== 7'b1111111 || an !== 4'b1110 || dp !== 1 || led !== 0)
            $fatal(1,"Startup display/reset mismatch");
        // Noise and overlapping A5 headers resynchronize without a reset.
        send_byte(8'h00,0); send_byte(8'ha5,0);
        packet(0,0);
        wait(dut.bridge.core_busy);
        // A complete header while busy must not begin another image.
        send_byte(8'ha5,0); send_byte(8'h5a,0); send_byte(8'hff,0);
        if (dut.bridge.receiving || !dut.bridge.core_busy)
            $fatal(1,"Header while busy entered the input parser");
        reply(0,0,{4'd0,predictions[0]});
        if (!led[2] || led[3] || led[7:4] !== predictions[0] || seg !== 7'b1111000)
            $fatal(1,"Prediction 7 display mismatch");
        packet(1,1); reply(4,1,0);
        if (!led[3] || starts != 1 || completed != 1 || led[7:4] !== predictions[0])
            $fatal(1,"Bad checksum ran inference or destroyed last result");
        packet(1,0); reply(8,0,{4'd0,predictions[1]});
        if (led[3]) $fatal(1,"Successful inference did not clear error");
        send_byte(8'ha5,0); send_byte(8'h5a,0); send_byte(8'hff,0);
        reply(12,2,0);
        send_byte(8'ha5,0); send_byte(8'h5a,0); send_byte(8'h33,1);
        repeat (CPB*2) @(negedge clk); reply(16,3,0);
        // Reset a partial frame, then embed a header inside a valid payload.
        send_byte(8'ha5,0); send_byte(8'h5a,0); send_byte(8'h55,0);
        reset_board();
        if (led !== 0 || seg !== 7'b1111111) $fatal(1,"Reset did not clear result");
        pixels[22*784]=8'ha5; pixels[22*784+1]=8'h5a;
        // Exact exported-weight integer reference for this modified image: 5.
        packet(22,0); reply(20,0,8'd5);
        if (starts != 3 || completed != 3) $fatal(1,"Invalid frames caused inference");
        $display("PASS tb_basys3_uart: 3 image inferences, checksum/timeout/framing/reset recovery, display and busy rejection");
        $finish;
    end
    initial begin #15000000; $fatal(1,"Board UART watchdog"); end
endmodule

`timescale 1ns/1ps
module tb_uart;
    localparam integer CPB = 868;
    reg clk = 0;
    always #5 clk = ~clk;
    reg rst = 1, rx = 1, tx_valid = 0;
    reg [7:0] tx_data = 0;
    wire [7:0] rx_data;
    wire rx_valid, framing_error, tx, tx_ready;
    integer received = 0, errors = 0, tx_received = 0;
    reg [7:0] expected_rx [0:7];
    reg [7:0] expected_tx [0:3];
    uart_rx #(.CLKS_PER_BIT(CPB)) receiver
        (.clk(clk), .rst(rst), .rx(rx), .data(rx_data), .valid(rx_valid), .framing_error(framing_error));
    uart_tx #(.CLKS_PER_BIT(CPB)) transmitter
        (.clk(clk), .rst(rst), .data(tx_data), .valid(tx_valid), .ready(tx_ready), .tx(tx));

    always @(posedge clk) if (!rst) begin
        if (rx_valid) begin
            if (received >= 8 || rx_data !== expected_rx[received])
                $fatal(1, "RX mismatch at %0d: %h", received, rx_data);
            received = received + 1;
        end
        if (framing_error) errors = errors + 1;
    end

    // Independent wire decoder: does not use the implementation's RX.
    initial begin : tx_monitor
        reg [7:0] value;
        integer bit_number;
        forever begin
            @(negedge tx);
            repeat (CPB/2) @(posedge clk);
            if (tx !== 0) $fatal(1, "TX start bit missing");
            for (bit_number=0; bit_number<8; bit_number=bit_number+1) begin
                repeat (CPB) @(posedge clk);
                value[bit_number] = tx;
            end
            repeat (CPB) @(posedge clk);
            if (tx !== 1) $fatal(1, "TX stop bit missing");
            if (tx_received >= 4 || value !== expected_tx[tx_received])
                $fatal(1, "TX mismatch at %0d: %h", tx_received, value);
            tx_received = tx_received + 1;
        end
    end

    task send_rx(input [7:0] value, input integer bit_clocks, input bit bad_stop);
        integer b;
        begin
            @(negedge clk); rx = 0;
            repeat (bit_clocks) @(negedge clk);
            for (b=0; b<8; b=b+1) begin
                rx = value[b];
                repeat (bit_clocks) @(negedge clk);
            end
            rx = !bad_stop;
            repeat (bit_clocks) @(negedge clk);
            rx = 1;
        end
    endtask

    task send_tx(input [7:0] value);
        begin
            while (!tx_ready) @(negedge clk);
            tx_data = value; tx_valid = 1;
            @(negedge clk); tx_valid = 0;
        end
    endtask

    initial begin
        expected_rx[0]=8'h00; expected_rx[1]=8'hff; expected_rx[2]=8'h55; expected_rx[3]=8'haa;
        expected_rx[4]=8'h81; expected_rx[5]=8'h42; expected_rx[6]=8'h5a; expected_rx[7]=8'ha5;
        expected_tx[0]=8'h00; expected_tx[1]=8'hff; expected_tx[2]=8'h5a; expected_tx[3]=8'ha5;
        repeat (8) @(negedge clk); rst=0;
        // Reject a false start shorter than half a bit.
        rx=0; repeat (CPB/4) @(negedge clk); rx=1;
        repeat (CPB) @(negedge clk);
        fork
            begin
                send_rx(8'h00, CPB, 0); send_rx(8'hff, CPB, 0);
                send_rx(8'h55, CPB, 0); send_rx(8'haa, CPB, 0);
                send_rx(8'h81, CPB-15, 0); send_rx(8'h42, CPB+15, 0);
                send_rx(8'h33, CPB, 1);
                repeat (CPB*2) @(negedge clk);
                send_rx(8'h5a, CPB, 0); send_rx(8'ha5, CPB, 0);
            end
            begin
                send_tx(8'h00); send_tx(8'hff); send_tx(8'h5a); send_tx(8'ha5);
            end
        join
        repeat (CPB*2) @(negedge clk);
        if (received != 8 || errors != 1 || tx_received != 4 || !tx_ready || tx !== 1)
            $fatal(1, "UART counts: RX=%0d errors=%0d TX=%0d", received, errors, tx_received);
        // Reset interrupts a partial byte without a spurious valid.
        rx=0; repeat (CPB*3) @(negedge clk); rst=1;
        repeat (5) @(negedge clk); rx=1;
        repeat (5) @(negedge clk); rst=0;
        repeat (CPB*12) @(negedge clk);
        if (received != 8) $fatal(1, "Spurious byte after reset");
        $display("PASS tb_uart: real 115200-baud divider, RX/TX, drift, framing and reset");
        $finish;
    end
    initial begin #5000000; $fatal(1, "UART watchdog"); end
endmodule

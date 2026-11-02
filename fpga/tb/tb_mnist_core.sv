`timescale 1ns/1ps
`default_nettype none

module tb_mnist_core;
    `include "generated_vectors.vh"
    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst = 1'b1;
    reg [7:0] pixel_data = 8'd0;
    reg pixel_valid = 1'b0, start = 1'b0;
    wire pixel_ready, image_ready, busy, done;
    wire [3:0] predicted_digit;
    mnist_core dut (.clk(clk), .rst(rst), .pixel_data(pixel_data),
        .pixel_valid(pixel_valid), .pixel_ready(pixel_ready), .image_ready(image_ready),
        .start(start), .busy(busy), .done(done), .predicted_digit(predicted_digit));

    reg [7:0] pixels [0:VECTOR_COUNT*784-1];
    reg signed [47:0] expected_acc [0:VECTOR_COUNT*32-1];
    reg signed [15:0] expected_hidden [0:VECTOR_COUNT*32-1];
    reg signed [47:0] expected_scores [0:VECTOR_COUNT*10-1];
    reg [3:0] expected_digits [0:VECTOR_COUNT-1];
    integer active_vector = -1;
    integer hidden_count = 0, score_count = 0;
    integer timeout_cycles = 27000;
    integer completed = 0;
    integer sample, i, ignored_plusarg;
    reg previous_done = 1'b0;
    reg [3:0] previous_prediction = 4'd0;

    // Observe the actual values committed at this edge, before DUT NBA updates.
    always @(posedge clk) begin
        if (!rst && active_vector >= 0) begin
            if (dut.hidden_commit) begin
                if (dut.neuron !== hidden_count[5:0])
                    $fatal(1, "Hidden commit ordering: vector=%0d expected=%0d got=%0d", active_vector, hidden_count, dut.neuron);
                if (dut.accumulator !== expected_acc[active_vector*32+hidden_count])
                    $fatal(1, "FC1 accumulator mismatch: vector=%0d neuron=%0d expected=%0d got=%0d", active_vector, hidden_count, expected_acc[active_vector*32+hidden_count], dut.accumulator);
                if (dut.hidden_value !== expected_hidden[active_vector*32+hidden_count])
                    $fatal(1, "Hidden mismatch: vector=%0d neuron=%0d expected=%0d got=%0d", active_vector, hidden_count, expected_hidden[active_vector*32+hidden_count], dut.hidden_value);
                hidden_count = hidden_count + 1;
            end
            if (dut.score_commit) begin
                if (hidden_count != 32 || dut.neuron !== score_count[5:0])
                    $fatal(1, "Output commit ordering: vector=%0d hidden_count=%0d score_count=%0d", active_vector, hidden_count, score_count);
                if (dut.accumulator !== expected_scores[active_vector*10+score_count])
                    $fatal(1, "Score mismatch: vector=%0d digit=%0d expected=%0d got=%0d", active_vector, score_count, expected_scores[active_vector*10+score_count], dut.accumulator);
                score_count = score_count + 1;
            end
        end
    end

    // Check observable behavior every cycle, including while loading and idle.
    always @(posedge clk) begin
        #1;
        if (rst) begin
            if ({busy, done, pixel_ready, image_ready, predicted_digit} !== 8'd0)
                $fatal(1, "Reset did not clear control outputs");
            previous_done = 1'b0;
            previous_prediction = 4'd0;
        end else begin
            if ((^{busy, done, pixel_ready, image_ready, predicted_digit}) === 1'bx)
                $fatal(1, "Unknown control output");
            if (done && previous_done) $fatal(1, "done lasted more than one cycle");
            if (!done && predicted_digit !== previous_prediction)
                $fatal(1, "Prediction changed outside a done cycle");
            if (busy && (pixel_ready || image_ready || done))
                $fatal(1, "Invalid busy/ready/done combination");
            previous_done = done;
            previous_prediction = predicted_digit;
        end
    end

    task automatic require_file(input string name);
        integer descriptor;
        begin
            descriptor = $fopen(name, "r");
            if (descriptor == 0) $fatal(1, "Cannot open vector file: %s", name);
            $fclose(descriptor);
        end
    endtask

    task automatic reset_core;
        begin
            @(negedge clk);
            rst = 1'b1;
            pixel_valid = 1'b0;
            start = 1'b0;
            active_vector = -1;
            repeat (3) begin @(posedge clk); #2; end
            @(negedge clk);
            rst = 1'b0;
        end
    endtask

    task automatic load_pixels(input integer vector_index, input integer count);
        integer index;
        begin
            for (index = 0; index < count; index = index + 1) begin
                @(negedge clk);
                // Deterministic bubbles exercise interrupted input streams.
                if (index % 17 == 5) begin
                    pixel_valid = 1'b0;
                    start = 1'b1; // Still too early, even during a gap.
                    @(posedge clk); #2;
                    if (busy || done) $fatal(1, "Early start accepted during pixel gap");
                    @(negedge clk);
                end
                if (pixel_ready !== 1'b1) $fatal(1, "Input unexpectedly not ready at pixel %0d", index);
                pixel_data = pixels[vector_index*784+index];
                pixel_valid = 1'b1;
                // Include the final handshake: start must still be ignored there.
                start = (index == 0 || index == 783 || index % 113 == 7);
                @(posedge clk); #2;
                if (busy || done) $fatal(1, "Early start accepted at pixel %0d", index);
            end
            @(negedge clk);
            pixel_valid = 1'b0;
            start = 1'b0;
        end
    endtask

    task automatic launch;
        integer waited;
        begin
            waited = 0;
            while (image_ready !== 1'b1 && waited < 8) begin
                @(posedge clk); #2;
                waited = waited + 1;
            end
            if (image_ready !== 1'b1) $fatal(1, "Image did not become ready after 784 pixels");
            if (pixel_ready !== 1'b0) $fatal(1, "Accepted more than 784 pixels");
            @(negedge clk);
            // An extra pixel presented with start must not overwrite the image.
            pixel_valid = 1'b1;
            pixel_data = 8'hff;
            start = 1'b1;
            @(posedge clk); #2;
            if (busy !== 1'b1) $fatal(1, "Complete image start was not accepted");
        end
    endtask

    task automatic run_vector(input integer vector_index);
        integer elapsed;
        begin
            active_vector = vector_index;
            hidden_count = 0;
            score_count = 0;
            load_pixels(vector_index, 784);
            launch;
            elapsed = 0;
            while (done !== 1'b1 && elapsed < timeout_cycles) begin
                @(negedge clk);
                // Attempt both a new start and a pixel write during inference.
                start = (elapsed >= 10 && elapsed <= 12);
                pixel_valid = (elapsed >= 10 && elapsed <= 12);
                pixel_data = 8'ha5;
                if (pixel_ready !== 1'b0) $fatal(1, "Input writable while busy");
                @(posedge clk); #2;
                elapsed = elapsed + 1;
            end
            if (done !== 1'b1) $fatal(1, "Inference timeout: vector=%0d cycles=%0d", vector_index, elapsed);
            if (hidden_count != 32 || score_count != 10)
                $fatal(1, "Missing commits: hidden=%0d scores=%0d", hidden_count, score_count);
            if (predicted_digit !== expected_digits[vector_index])
                $fatal(1, "Prediction mismatch: vector=%0d expected=%0d got=%0d", vector_index, expected_digits[vector_index], predicted_digit);
            $display("PASS vector=%0d digit=%0d latency=%0d cycles (%0d ns)", vector_index, predicted_digit, elapsed, elapsed*10);
            completed = completed + 1;
            @(negedge clk);
            pixel_valid = 1'b0;
            start = 1'b0;
            active_vector = -1;
            repeat (3) begin
                @(posedge clk); #2;
                if (done !== 1'b0) $fatal(1, "done did not return low");
            end
        end
    endtask

    initial begin
        ignored_plusarg = $value$plusargs("timeout_cycles=%d", timeout_cycles);
        require_file("pixels.mem");
        require_file("fc1_accumulators.mem");
        require_file("hidden.mem");
        require_file("scores.mem");
        require_file("predictions.mem");
        $readmemh("pixels.mem", pixels);
        $readmemh("fc1_accumulators.mem", expected_acc);
        $readmemh("hidden.mem", expected_hidden);
        $readmemh("scores.mem", expected_scores);
        $readmemh("predictions.mem", expected_digits);
        for (i = 0; i < VECTOR_COUNT*784; i = i + 1)
            if ((^pixels[i]) === 1'bx) $fatal(1, "Unknown or missing pixel word %0d", i);
        for (i = 0; i < VECTOR_COUNT*32; i = i + 1)
            if ((^{expected_acc[i], expected_hidden[i]}) === 1'bx)
                $fatal(1, "Unknown or missing hidden reference %0d", i);
        for (i = 0; i < VECTOR_COUNT*10; i = i + 1)
            if ((^expected_scores[i]) === 1'bx) $fatal(1, "Unknown or missing score %0d", i);
        for (i = 0; i < VECTOR_COUNT; i = i + 1)
            if ((^expected_digits[i]) === 1'bx || expected_digits[i] > 4'd9)
                $fatal(1, "Invalid prediction reference %0d", i);

        reset_core;
        // Abandon a partial image, including a pending normalization write.
        load_pixels(0, 37);
        // load_pixels returns at the falling edge before the final LUT write.
        rst = 1'b1;
        reset_core;
        $display("PASS reset during pixel loading");

        // Abandon the first layer while its MAC pipeline is populated.
        load_pixels(0, 784);
        launch;
        @(negedge clk); start = 1'b0; pixel_valid = 1'b0;
        repeat (17) @(posedge clk);
        reset_core;
        run_vector(0);
        $display("PASS reset during first-layer MAC and recovery");

        // Run every exported vector without an intervening reset.
        for (sample = 0; sample < VECTOR_COUNT; sample = sample + 1) run_vector(sample);

        // Abandon the second layer and prove that stale hidden data cannot leak.
        load_pixels(0, 784);
        launch;
        @(negedge clk); start = 1'b0; pixel_valid = 1'b0;
        i = 0;
        while (!(dut.layer && dut.product_valid) && i < timeout_cycles) begin
            @(posedge clk); #2;
            i = i + 1;
        end
        if (i >= timeout_cycles) $fatal(1, "Timeout waiting for second-layer reset test");
        reset_core;
        run_vector(VECTOR_COUNT-1);
        $display("PASS reset during second-layer MAC and recovery");
        $display("PASS tb_mnist_core: %0d exported vectors, %0d complete inferences; all intermediate values and protocol checks matched", VECTOR_COUNT, completed);
        $finish;
    end

    initial begin
        #1000000000;
        $fatal(1, "Global simulation watchdog expired");
    end
endmodule

`default_nettype wire

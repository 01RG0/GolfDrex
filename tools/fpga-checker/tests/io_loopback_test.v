// Test 5: I/O pin loopback test
// SETUP: physically wire LOOPBACK_OUT pin to LOOPBACK_IN pin on the board header.
// PASS: LED on = all patterns received correctly over 1000 cycles.
// FAIL: LED blinks = mismatched pattern (bad solder, damaged I/O bank, wrong voltage).

module io_loopback_test #(
    parameter CLK_FREQ_HZ  = 100_000_000,
    parameter TEST_CYCLES  = 1000
)(
    input  wire clk,
    input  wire rst_n,
    output reg  loopback_out,   // connect this pin to loopback_in physically
    input  wire loopback_in,
    output reg  led_pass,
    output reg  led_fail
);
    // PRBS-7 (pseudo-random bit sequence, polynomial x^7+x^6+1)
    // Provides better pin stress than a simple toggle.
    reg [6:0] lfsr;
    wire      prbs_bit = lfsr[6] ^ lfsr[5];

    reg [9:0]  cycle;
    reg [6:0]  rx_lfsr;  // shadow LFSR to predict expected value
    reg        started;
    reg        error;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            lfsr         <= 7'h7F;
            rx_lfsr      <= 7'h7F;
            loopback_out <= 0;
            led_pass     <= 0;
            led_fail     <= 0;
            cycle        <= 0;
            started      <= 0;
            error        <= 0;
        end else if (cycle < TEST_CYCLES) begin
            // Drive output
            loopback_out <= prbs_bit;
            lfsr         <= {lfsr[5:0], prbs_bit};

            // Check input (1-cycle pipeline delay for I/O register)
            if (started) begin
                // expected = previous prbs_bit = previous rx_lfsr[6]^rx_lfsr[5]
                if (loopback_in !== (rx_lfsr[6] ^ rx_lfsr[5]))
                    error <= 1;
                rx_lfsr <= {rx_lfsr[5:0], rx_lfsr[6] ^ rx_lfsr[5]};
            end
            started <= 1;
            cycle   <= cycle + 1;

        end else begin
            if (!error) led_pass <= 1;
            else        led_fail <= 1;
        end
    end
endmodule

// Top-level wrapper — edit PIN assignments in constraints file
module io_loopback_top (
    input  wire clk,
    input  wire rst_n,
    output wire loopback_out,
    input  wire loopback_in,
    output wire led_pass,
    output wire led_fail
);
    io_loopback_test #(
        .CLK_FREQ_HZ(100_000_000),
        .TEST_CYCLES(1000)
    ) test (
        .clk(clk), .rst_n(rst_n),
        .loopback_out(loopback_out),
        .loopback_in(loopback_in),
        .led_pass(led_pass),
        .led_fail(led_fail)
    );
endmodule

// Testbench with ideal loopback
`ifdef SIMULATION
module io_loopback_test_tb;
    reg clk = 0, rst_n = 0;
    wire lo, lp, lf;
    reg  li;
    io_loopback_test dut(.clk(clk),.rst_n(rst_n),.loopback_out(lo),.loopback_in(li),.led_pass(lp),.led_fail(lf));
    always #5 clk = ~clk;
    always @(posedge clk) li <= lo;  // perfect 1-cycle loopback
    initial begin
        #20 rst_n = 1;
        wait (lp || lf);
        if (lp) $display("PASS: I/O loopback all correct");
        else    $display("FAIL: I/O loopback mismatch");
        $finish;
    end
endmodule
`endif

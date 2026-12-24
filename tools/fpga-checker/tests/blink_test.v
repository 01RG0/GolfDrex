// Test 1: Clock + LUT smoke test
// PASS condition: LED blinks at ~1 Hz
// Works on ANY FPGA with a clock input.
// Adjust CLK_FREQ_HZ to match your board's oscillator.

module blink_test #(
    parameter CLK_FREQ_HZ = 100_000_000  // change to your board's clock
)(
    input  wire clk,
    input  wire rst_n,   // active-low reset (tie to 1'b1 if no reset button)
    output reg  led
);
    localparam HALF_PERIOD = CLK_FREQ_HZ / 2;
    reg [26:0] counter;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            counter <= 0;
            led     <= 0;
        end else if (counter >= HALF_PERIOD - 1) begin
            counter <= 0;
            led     <= ~led;
        end else begin
            counter <= counter + 1;
        end
    end
endmodule

// Testbench — simulate 3 seconds at 10 MHz (fast sim)
`ifdef SIMULATION
module blink_test_tb;
    parameter CLK_MHZ = 10;
    reg clk = 0, rst_n = 0;
    wire led;
    blink_test #(.CLK_FREQ_HZ(CLK_MHZ * 1_000_000)) dut(.clk(clk),.rst_n(rst_n),.led(led));
    always #50 clk = ~clk;  // 10 MHz
    integer toggles = 0;
    always @(posedge led or negedge led) toggles = toggles + 1;
    initial begin
        #100 rst_n = 1;
        #(3_000_000_000 / CLK_MHZ);  // 3 s worth of cycles
        if (toggles >= 4) $display("PASS: LED toggled %0d times", toggles);
        else              $display("FAIL: only %0d toggles", toggles);
        $finish;
    end
endmodule
`endif

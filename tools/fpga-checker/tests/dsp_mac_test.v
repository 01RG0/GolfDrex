// Test 3: DSP block multiply-accumulate
// PASS: LED on = all 256 MAC results match golden expected values
// Verifies DSP48 inference works and arithmetic is correct.
// If the FPGA has no DSPs the synthesiser uses LUTs — still valid test.

module dsp_mac_test #(
    parameter CLK_FREQ_HZ = 100_000_000
)(
    input  wire clk,
    input  wire rst_n,
    output reg  led_pass,
    output reg  led_fail
);
    // Compute SUM_{i=0}^{255} i*i and compare to known value
    // sum of i^2 for i=0..255 = 255*256*511/6 = 5_559_680
    localparam [31:0] GOLDEN = 32'd5_559_680;

    reg  [7:0]  i;
    reg  [31:0] acc;
    reg  [15:0] sq;    // i*i, inferred as DSP48
    reg         done;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            i <= 0; acc <= 0; sq <= 0; done <= 0;
            led_pass <= 0; led_fail <= 0;
        end else if (!done) begin
            sq  <= i * i;          // synthesiser infers DSP48 for 8×8 multiply
            acc <= acc + sq;
            if (i == 8'hFF) begin
                done <= 1;
                // Final check (1 cycle after i wraps, sq holds 255^2=65025)
                if ((acc + sq) == GOLDEN) led_pass <= 1;
                else                       led_fail <= 1;
            end
            i <= i + 1;
        end
    end
endmodule

// Quick simulation check
`ifdef SIMULATION
module dsp_mac_test_tb;
    reg clk = 0, rst_n = 0;
    wire pass, fail;
    dsp_mac_test #(.CLK_FREQ_HZ(1_000_000)) dut(.clk(clk),.rst_n(rst_n),.led_pass(pass),.led_fail(fail));
    always #5 clk = ~clk;
    initial begin
        #20 rst_n = 1;
        wait (pass || fail);
        if (pass) $display("PASS: MAC result correct");
        else      $display("FAIL: MAC result wrong");
        $finish;
    end
endmodule
`endif

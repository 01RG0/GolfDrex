// Test 4: PLL lock at 100 MHz
// PASS: LED on = PLL locked. LED blinking = PLL lost lock (noise/supply issue).
// This is a Xilinx MMCME2_BASE instantiation.
// For Intel: replace with ALTPLL. For Lattice ECP5: use EHXPLLL. For iCE40: SB_PLL40_CORE.

// ── Xilinx version (Artix-7, Zynq, Spartan-7, Kria) ─────────────────────
module pll_lock_test_xilinx (
    input  wire clk_in,     // board oscillator (e.g. 12 MHz or 100 MHz)
    input  wire rst,        // active-high
    output wire clk_100,    // 100 MHz output
    output wire locked,     // HIGH when PLL is stable — connect to LED
    output wire led         // same as locked, for board header
);
    // Adjust CLKFBOUT_MULT_F and CLKOUT0_DIVIDE_F so:
    // VCO = clk_in_MHz * MULT must be 600–1200 MHz (Artix-7 speed grade 2)
    // Example: 12 MHz in, MULT=50, DIVIDE=1, OUT_DIVIDE=6 → 100 MHz out
    // Example: 100 MHz in, MULT=8, DIVIDE=1, OUT_DIVIDE=8 → 100 MHz out
    MMCME2_BASE #(
        .CLKIN1_PERIOD   (10.0),    // input period in ns (10 ns = 100 MHz) — EDIT THIS
        .CLKFBOUT_MULT_F (8.0),     // VCO = 100 * 8 = 800 MHz — EDIT THIS
        .CLKOUT0_DIVIDE_F(8.0),     // 800 / 8 = 100 MHz — EDIT THIS
        .DIVCLK_DIVIDE   (1)
    ) mmcm (
        .CLKIN1  (clk_in),
        .CLKFBIN (clkfb),
        .CLKOUT0 (clk_100),
        .CLKFBOUT(clkfb),
        .LOCKED  (locked),
        .RST     (rst),
        .PWRDWN  (1'b0)
    );
    wire clkfb;
    assign led = locked;

    // Watchdog: if lock is lost after being acquired, blink LED
    // (not shown — keep it simple; lost lock will just turn LED off)
endmodule

// ── Intel Cyclone IV/V version ────────────────────────────────────────────
// Replace the MMCME2_BASE above with:
//   altpll #(.intended_device_family("Cyclone IV E"),
//            .inclk0_input_frequency(10000),  // 100 MHz = 10000 ps period
//            .clk0_multiply_by(1), .clk0_divide_by(1)) pll_inst (
//       .inclk({1'b0, clk_in}), .clk(clk_100), .locked(locked));

// ── Lattice ECP5 version ──────────────────────────────────────────────────
// EHXPLLL #(.CLKI_DIV(1), .CLKFB_DIV(1), .CLKOP_DIV(6),
//           .CLKOS_DIV(1), .CLKOS2_DIV(1), .CLKOS3_DIV(1),
//           .FEEDBK_PATH("CLKOP")) pll (.CLKI(clk_in), .CLKOP(clk_100), .LOCK(locked));

// ── Testbench ─────────────────────────────────────────────────────────────
`ifdef SIMULATION
module pll_lock_test_tb;
    // Note: MMCME2_BASE simulation requires Xilinx unisim library.
    // Run in Vivado simulator with: vlog -sv -L unisims_ver pll_lock_test.v
    reg clk_in = 0, rst = 1;
    wire clk_100, locked, led;
    pll_lock_test_xilinx dut(.clk_in(clk_in),.rst(rst),.clk_100(clk_100),.locked(locked),.led(led));
    always #5 clk_in = ~clk_in;  // 100 MHz
    initial begin
        #100 rst = 0;
        #10000;
        if (locked) $display("PASS: PLL locked");
        else        $display("FAIL: PLL not locked after 10us");
        $finish;
    end
endmodule
`endif

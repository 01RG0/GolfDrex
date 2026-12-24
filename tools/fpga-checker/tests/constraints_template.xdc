# Xilinx XDC constraints template
# Edit pin names and standards to match YOUR board.
# Common boards: Arty A7-35T, PYNQ-Z2, ZedBoard, KV260, Nexys A7

# ── Clock ──────────────────────────────────────────────────────────────────
# Arty A7: E3 (100 MHz)  |  PYNQ-Z2: H16 (125 MHz)  |  Nexys A7: E3 (100 MHz)
set_property PACKAGE_PIN E3        [get_ports clk]
set_property IOSTANDARD  LVCMOS33  [get_ports clk]
create_clock -period 10.000 -name sys_clk [get_ports clk]

# ── Reset (active low, push button) ───────────────────────────────────────
set_property PACKAGE_PIN C2        [get_ports rst_n]
set_property IOSTANDARD  LVCMOS33  [get_ports rst_n]

# ── LEDs ──────────────────────────────────────────────────────────────────
# Arty A7: H5 H4 J5 J2  |  PYNQ-Z2: R14 P14 N16 M14
set_property PACKAGE_PIN H5        [get_ports led]
set_property IOSTANDARD  LVCMOS33  [get_ports led]

set_property PACKAGE_PIN H4        [get_ports led_pass]
set_property IOSTANDARD  LVCMOS33  [get_ports led_pass]

set_property PACKAGE_PIN J5        [get_ports led_fail]
set_property IOSTANDARD  LVCMOS33  [get_ports led_fail]

# ── I/O Loopback pins (Test 5) — wire these two together physically ───────
# Use PMOD header pins — Arty A7 PMODA: G13 B11 A11 D12 D13 B18 A18 K16
set_property PACKAGE_PIN G13       [get_ports loopback_out]
set_property IOSTANDARD  LVCMOS33  [get_ports loopback_out]

set_property PACKAGE_PIN B11       [get_ports loopback_in]
set_property IOSTANDARD  LVCMOS33  [get_ports loopback_in]

# ── Timing constraints ────────────────────────────────────────────────────
# Relax I/O timing for loopback test (single board, no external timing requirement)
set_input_delay  -clock sys_clk -max 5.0 [get_ports loopback_in]
set_input_delay  -clock sys_clk -min 0.0 [get_ports loopback_in]
set_output_delay -clock sys_clk -max 5.0 [get_ports loopback_out]
set_output_delay -clock sys_clk -min 0.0 [get_ports loopback_out]

# ── Board-specific notes ──────────────────────────────────────────────────
# KV260: use Vivado platform design. PL I/O on PMOD headers:
#   PMOD1: B6 C6 B5 C5 B4 B3 A3 A4  (all LVCMOS33 on 3.3V bank)
# Nexys A7: LEDs on H17 K15 J13 N14 R18 V17 U17 U16
# ZedBoard: LEDs on T22 T21 U22 U21 V22 W22 U19 U14

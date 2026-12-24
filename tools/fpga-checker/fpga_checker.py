#!/usr/bin/env python3
"""
FPGA Chip Checker — GolfDrex Project
Checks whether any FPGA chip meets project requirements.
Usage:
  python fpga_checker.py <chip_name>          # e.g. xc7a35t, xck26, 5CEFA7
  python fpga_checker.py --manual             # enter specs manually
  python fpga_checker.py --list               # show all known chips
"""

import sys
import json
import textwrap

# ── Minimum requirements for GolfDrex ──────────────────────────────────────
REQUIREMENTS = {
    "luts":        {"min": 20_000,  "rec": 60_000,  "ideal": 117_000, "unit": "LUTs"},
    "bram_kb":     {"min": 144,     "rec": 500,     "ideal": 1_152,   "unit": "KB BRAM"},
    "dsps":        {"min": 16,      "rec": 64,      "ideal": 1_248,   "unit": "DSPs"},
    "user_io":     {"min": 40,      "rec": 100,     "ideal": 189,     "unit": "user I/O"},
    "clk_mhz":     {"min": 100,     "rec": 200,     "ideal": 300,     "unit": "MHz max"},
    "has_pll":     {"required": True,                                  "unit": "PLL/MMCM"},
    "has_ps":      {"required": False,                                 "unit": "ARM PS core"},
}

# ── Chip database ───────────────────────────────────────────────────────────
# Fields: luts, bram_kb, dsps, user_io, clk_mhz, has_pll, has_ps, vendor, family, notes
CHIPS = {
    # ── AMD/Xilinx — Kria / Zynq UltraScale+ ──
    "xck26": {
        "name": "AMD Kria XCK26 (KV260/KR260)",
        "luts": 117_000, "bram_kb": 1_152, "dsps": 1_248,
        "user_io": 189, "clk_mhz": 300, "has_pll": True, "has_ps": True,
        "vendor": "AMD", "family": "Zynq UltraScale+",
        "notes": "Project primary target. No URAMs (start at ZU7+). PS = quad Cortex-A53 @ 1.333 GHz.",
    },
    "zu3eg": {
        "name": "AMD Zynq UltraScale+ ZU3EG",
        "luts": 70_560, "bram_kb": 912, "dsps": 360,
        "user_io": 252, "clk_mhz": 300, "has_pll": True, "has_ps": True,
        "vendor": "AMD", "family": "Zynq UltraScale+",
        "notes": "PS = dual Cortex-A53 + dual Cortex-R5. Good alternative.",
    },
    "zu2eg": {
        "name": "AMD Zynq UltraScale+ ZU2EG",
        "luts": 47_232, "bram_kb": 576, "dsps": 240,
        "user_io": 252, "clk_mhz": 300, "has_pll": True, "has_ps": True,
        "vendor": "AMD", "family": "Zynq UltraScale+",
        "notes": "Tight on LUTs for full FINN stack. BRAM borderline.",
    },
    # ── AMD/Xilinx — Zynq-7000 ──
    "xc7z020": {
        "name": "AMD Zynq-7020",
        "luts": 53_200, "bram_kb": 630, "dsps": 220,
        "user_io": 200, "clk_mhz": 200, "has_pll": True, "has_ps": True,
        "vendor": "AMD", "family": "Zynq-7000",
        "notes": "PS = dual Cortex-A9 @ 667–866 MHz. Very common, cheap dev boards (PYNQ-Z2, ZedBoard).",
    },
    "xc7z010": {
        "name": "AMD Zynq-7010",
        "luts": 17_600, "bram_kb": 240, "dsps": 80,
        "user_io": 100, "clk_mhz": 200, "has_pll": True, "has_ps": True,
        "vendor": "AMD", "family": "Zynq-7000",
        "notes": "Too small for full GolfDrex FINN stack. OK for AEB FSM only.",
    },
    "xc7z045": {
        "name": "AMD Zynq-7045",
        "luts": 218_600, "bram_kb": 2_628, "dsps": 900,
        "user_io": 362, "clk_mhz": 200, "has_pll": True, "has_ps": True,
        "vendor": "AMD", "family": "Zynq-7000",
        "notes": "Overkill but very capable. Found on ZC706 eval board.",
    },
    # ── AMD/Xilinx — Artix-7 (PL only, no PS) ──
    "xc7a35t": {
        "name": "AMD Artix-7 35T",
        "luts": 20_800, "bram_kb": 360, "dsps": 90,
        "user_io": 170, "clk_mhz": 200, "has_pll": True, "has_ps": False,
        "vendor": "AMD", "family": "Artix-7",
        "notes": "No PS — needs external MCU (RPi/Arduino) for ROS2. FINN model fits but tight.",
    },
    "xc7a100t": {
        "name": "AMD Artix-7 100T",
        "luts": 63_400, "bram_kb": 1_188, "dsps": 240,
        "user_io": 300, "clk_mhz": 200, "has_pll": True, "has_ps": False,
        "vendor": "AMD", "family": "Artix-7",
        "notes": "Good PL-only option. Pair with RPi5 for ROS2.",
    },
    "xc7a200t": {
        "name": "AMD Artix-7 200T",
        "luts": 134_600, "bram_kb": 2_268, "dsps": 740,
        "user_io": 400, "clk_mhz": 200, "has_pll": True, "has_ps": False,
        "vendor": "AMD", "family": "Artix-7",
        "notes": "Large Artix-7. Very comfortable for FINN. No PS.",
    },
    # ── AMD/Xilinx — Spartan-7 (budget) ──
    "xc7s50": {
        "name": "AMD Spartan-7 50",
        "luts": 32_600, "bram_kb": 540, "dsps": 120,
        "user_io": 250, "clk_mhz": 200, "has_pll": True, "has_ps": False,
        "vendor": "AMD", "family": "Spartan-7",
        "notes": "Budget option. No PS. FINN model fits with care.",
    },
    "xc7s15": {
        "name": "AMD Spartan-7 15",
        "luts": 8_000, "bram_kb": 180, "dsps": 20,
        "user_io": 100, "clk_mhz": 200, "has_pll": True, "has_ps": False,
        "vendor": "AMD", "family": "Spartan-7",
        "notes": "Too small for FINN. AEB FSM only.",
    },
    # ── Intel/Altera — Cyclone V ──
    "5cefa7": {
        "name": "Intel Cyclone V E A7",
        "luts": 149_000, "bram_kb": 5_662, "dsps": 150,
        "user_io": 288, "clk_mhz": 240, "has_pll": True, "has_ps": False,
        "vendor": "Intel", "family": "Cyclone V",
        "notes": "No FINN support (Xilinx-only). Use hls4ml with Quartus. No PS.",
    },
    "5cseba6": {
        "name": "Intel Cyclone V SoC (Terasic DE10-Nano)",
        "luts": 110_000, "bram_kb": 5_662, "dsps": 112,
        "user_io": 288, "clk_mhz": 200, "has_pll": True, "has_ps": True,
        "vendor": "Intel", "family": "Cyclone V SoC",
        "notes": "PS = dual Cortex-A9 @ 925 MHz. FINN unsupported — use hls4ml. Popular board.",
    },
    # ── Intel/Altera — Cyclone IV ──
    "ep4ce22": {
        "name": "Intel Cyclone IV EP4CE22",
        "luts": 22_320, "bram_kb": 594, "dsps": 66,
        "user_io": 154, "clk_mhz": 170, "has_pll": True, "has_ps": False,
        "vendor": "Intel", "family": "Cyclone IV",
        "notes": "Common cheap dev boards. FINN unsupported. Use hls4ml.",
    },
    # ── Lattice — ECP5 ──
    "lfe5u-85f": {
        "name": "Lattice ECP5 85F",
        "luts": 84_000, "bram_kb": 3_888, "dsps": 156,
        "user_io": 381, "clk_mhz": 200, "has_pll": True, "has_ps": False,
        "vendor": "Lattice", "family": "ECP5",
        "notes": "Open-source toolchain (nextpnr + Yosys). FINN unsupported. Good for safety MCU gateware.",
    },
    "lfe5u-25f": {
        "name": "Lattice ECP5 25F",
        "luts": 24_000, "bram_kb": 1_008, "dsps": 28,
        "user_io": 197, "clk_mhz": 200, "has_pll": True, "has_ps": False,
        "vendor": "Lattice", "family": "ECP5",
        "notes": "Open toolchain. Too small for FINN. AEB FSM + CAN only.",
    },
    # ── Lattice — iCE40 ──
    "ice40hx8k": {
        "name": "Lattice iCE40 HX8K",
        "luts": 7_680, "bram_kb": 128, "dsps": 0,
        "user_io": 206, "clk_mhz": 100, "has_pll": True, "has_ps": False,
        "vendor": "Lattice", "family": "iCE40",
        "notes": "Too small for FINN. Good for AEB FSM + E-stop safety only.",
    },
    # ── Gowin ──
    "gw2ar-18": {
        "name": "Gowin GW2AR-18 (Tang Nano 20K)",
        "luts": 20_736, "bram_kb": 828, "dsps": 48,
        "user_io": 83, "clk_mhz": 200, "has_pll": True, "has_ps": False,
        "vendor": "Gowin", "family": "Arora",
        "notes": "Very cheap. FINN unsupported. Limited I/O. Prototype only.",
    },
    "gw5a-25": {
        "name": "Gowin GW5A-25 (Tang Mega 138K Nano)",
        "luts": 27_000, "bram_kb": 1_872, "dsps": 36,
        "user_io": 108, "clk_mhz": 200, "has_pll": True, "has_ps": False,
        "vendor": "Gowin", "family": "Arora V",
        "notes": "Newer Gowin, Vivado-incompatible. FINN unsupported.",
    },
}

# ── FINN toolchain compatibility ────────────────────────────────────────────
FINN_COMPATIBLE_VENDORS = {"AMD"}  # only Xilinx/AMD parts are FINN-supported
FINN_COMPATIBLE_FAMILIES = {
    "Zynq UltraScale+", "Zynq-7000", "Artix-7", "Spartan-7",
    "Kria", "Artix UltraScale+", "Kintex-7", "Kintex UltraScale+"
}

# ── Helpers ─────────────────────────────────────────────────────────────────
PASS  = "\033[92m✔\033[0m"
FAIL  = "\033[91m✘\033[0m"
WARN  = "\033[93m⚠\033[0m"
RESET = "\033[0m"
BOLD  = "\033[1m"


def level(val, req):
    """Return 'PASS', 'WARN' (meets min but below rec), or 'FAIL'."""
    if val >= req["rec"]:
        return "PASS"
    if val >= req["min"]:
        return "WARN"
    return "FAIL"


def icon(status):
    return {"PASS": PASS, "WARN": WARN, "FAIL": FAIL}[status]


def check_chip(specs: dict) -> dict:
    """Run all checks against a spec dict. Returns results dict."""
    results = {}

    for key, req in REQUIREMENTS.items():
        if "required" in req:  # boolean check
            val = specs.get(key, False)
            if req["required"] and not val:
                results[key] = {"status": "WARN", "val": val, "req": req}
            else:
                results[key] = {"status": "PASS", "val": val, "req": req}
        else:  # numeric check
            val = specs.get(key, 0)
            st = level(val, req)
            results[key] = {"status": st, "val": val, "req": req}

    # FINN compatibility
    vendor = specs.get("vendor", "")
    family = specs.get("family", "")
    finn_ok = vendor in FINN_COMPATIBLE_VENDORS and family in FINN_COMPATIBLE_FAMILIES
    results["finn_support"] = {"status": "PASS" if finn_ok else "WARN",
                                "val": finn_ok, "finn_note": "" if finn_ok else
                                "Use hls4ml instead (Quartus/nextpnr path)"}
    return results


def print_report(chip_name: str, specs: dict, results: dict):
    name = specs.get("name", chip_name.upper())
    print(f"\n{BOLD}═══════════════════════════════════════════════════{RESET}")
    print(f"{BOLD}  GolfDrex FPGA Compatibility Report{RESET}")
    print(f"  Chip : {name}")
    print(f"  Family: {specs.get('family','?')} ({specs.get('vendor','?')})")
    print(f"{'═══════════════════════════════════════════════════'}")

    rows = [
        ("luts",      f"{specs.get('luts',0):,}",          "LUTs"),
        ("bram_kb",   f"{specs.get('bram_kb',0):,} KB",    "BRAM"),
        ("dsps",      f"{specs.get('dsps',0):,}",          "DSPs"),
        ("user_io",   f"{specs.get('user_io',0):,}",       "User I/O"),
        ("clk_mhz",   f"{specs.get('clk_mhz',0)} MHz",     "Max clock"),
        ("has_pll",   str(specs.get("has_pll", False)),     "PLL/MMCM"),
        ("has_ps",    str(specs.get("has_ps", False)),      "ARM PS core"),
        ("finn_support", "Yes" if results["finn_support"]["val"] else "No", "FINN toolchain"),
    ]

    for key, display_val, label in rows:
        r = results[key]
        st = r["status"]
        ico = icon(st)
        if key in ("luts", "bram_kb", "dsps", "user_io", "clk_mhz"):
            req = r["req"]
            detail = f"  min {req['min']:,} / rec {req['rec']:,} {req['unit']}"
        elif key == "finn_support":
            detail = f"  {r.get('finn_note','')}"
        else:
            detail = ""
        print(f"  {ico} {label:<18} {display_val:<18}{detail}")

    # Overall verdict
    statuses = [r["status"] for r in results.values()]
    if "FAIL" in statuses:
        verdict = f"\033[91m{BOLD}VERDICT: NOT SUITABLE — hard requirements missed{RESET}"
    elif statuses.count("WARN") >= 3:
        verdict = f"\033[93m{BOLD}VERDICT: MARGINAL — will work but tight, see warnings{RESET}"
    elif "WARN" in statuses:
        verdict = f"\033[93m{BOLD}VERDICT: ACCEPTABLE — meets minimums, below recommended{RESET}"
    else:
        verdict = f"\033[92m{BOLD}VERDICT: FULLY COMPATIBLE ✔{RESET}"

    print(f"\n  {verdict}")

    if specs.get("notes"):
        print(f"\n  Note: {specs['notes']}")

    # Guidance
    has_ps = specs.get("has_ps", False)
    finn_ok = results["finn_support"]["val"]
    if not finn_ok:
        print(f"\n  {WARN} FINN unsupported on this vendor/family.")
        print(f"     → Use hls4ml with Vivado HLS / Quartus as synthesis back-end.")
    if not has_ps:
        print(f"\n  {WARN} No ARM PS core.")
        print(f"     → Pair with Raspberry Pi 5 (ROS2 host) + SPI/UART to PL.")
        print(f"     → Or Teensy 4.1 for safety MCU with micro-ROS.")

    print()

    # Test instructions
    print(f"{BOLD}  Hardware Test Suite{RESET}")
    print(f"  Run these after powering up the chip for the first time:\n")
    print(f"  1. blink_test.v        — clock + LUT smoke test  (LED blinks = alive)")
    print(f"  2. bram_march_test.v   — MARCH-C BRAM integrity  (LED on = all passed)")
    print(f"  3. dsp_mac_test.v      — DSP48 multiply-accum   (LED on = correct sum)")
    print(f"  4. pll_lock_test.v     — PLL locks at 100 MHz    (LED on = locked)")
    print(f"  5. io_loopback_test.v  — I/O pin loopback        (wire pin A→B, LED=pass)")
    print(f"\n  Synthesis: use Vivado (AMD) or Quartus (Intel) or nextpnr (Lattice/Gowin)")
    print(f"  Constraints: edit tests/constraints_template.xdc with your board's pins")
    print(f"{'═══════════════════════════════════════════════════'}\n")


def manual_input():
    print("\nManual spec entry — press Enter to skip optional fields\n")
    specs = {}
    specs["name"]     = input("Chip name/description: ").strip() or "Custom Chip"
    specs["vendor"]   = input("Vendor (AMD/Intel/Lattice/Gowin/Other): ").strip() or "Other"
    specs["family"]   = input("Family (e.g. Artix-7, Cyclone V): ").strip() or "Unknown"
    specs["luts"]     = int(input("Logic cells / LUT-4 equiv: ").strip() or 0)
    specs["bram_kb"]  = int(input("Block RAM (KB): ").strip() or 0)
    specs["dsps"]     = int(input("DSP blocks: ").strip() or 0)
    specs["user_io"]  = int(input("User I/O pins: ").strip() or 0)
    specs["clk_mhz"]  = int(input("Max clock (MHz): ").strip() or 0)
    specs["has_pll"]  = input("Has PLL/MMCM? (y/n): ").strip().lower() == "y"
    specs["has_ps"]   = input("Has ARM PS core? (y/n): ").strip().lower() == "y"
    specs["notes"]    = ""
    return specs


def list_chips():
    print(f"\n{'Chip key':<20} {'Name':<45} {'LUTs':>8}  FINN?  PS?")
    print("─" * 90)
    for key, s in sorted(CHIPS.items()):
        finn = "Yes" if s["vendor"] in FINN_COMPATIBLE_VENDORS and s["family"] in FINN_COMPATIBLE_FAMILIES else "No "
        ps   = "Yes" if s["has_ps"] else "No "
        print(f"  {key:<18} {s['name']:<45} {s['luts']:>8,}  {finn}    {ps}")
    print()


def main():
    args = sys.argv[1:]

    if not args or "--help" in args or "-h" in args:
        print(__doc__)
        return

    if "--list" in args:
        list_chips()
        return

    if "--manual" in args:
        specs = manual_input()
        results = check_chip(specs)
        print_report("custom", specs, results)
        return

    chip_key = args[0].lower().replace(" ", "").replace("-", "")
    # Try exact match first, then fuzzy
    match = CHIPS.get(chip_key)
    if not match:
        # Try substring match
        candidates = [k for k in CHIPS if chip_key in k or k in chip_key]
        if len(candidates) == 1:
            chip_key = candidates[0]
            match = CHIPS[chip_key]
        elif len(candidates) > 1:
            print(f"Ambiguous — did you mean one of: {', '.join(candidates)}")
            return
        else:
            print(f"Chip '{args[0]}' not in database.")
            print("Run with --list to see all chips, or --manual to enter specs.")
            return

    results = check_chip(match)
    print_report(chip_key, match, results)


if __name__ == "__main__":
    main()

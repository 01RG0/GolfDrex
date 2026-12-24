# Safety MCU Language Comparison
## Autonomous Golf Cart — AEB Watchdog, E-stop Monitor, CAN Arbitration Backup

**Target hardware:** Arduino Mega 2560 (ATmega2560, 8-bit AVR, 16 MHz, 8 KB SRAM, 256 KB flash)
**Upgrade path:** STM32 Cortex-M4/M7 with hardware MPU
**Date:** 2024-12 (research sources confirmed to late 2025)

---

## Comparison Table

Ratings: ✓ Good / ~ Partial / ✗ Poor / — Not applicable

| Criterion | C (bare-metal) | C++ bare-metal (no RTTI/ex) | C++ + FreeRTOS | Rust (no_std) | Ada / SPARK | MicroPython | Arduino "language" |
|---|---|---|---|---|---|---|---|
| **Timing determinism <100 ms** | ✓ Full control | ✓ Full control | ✓ HW WDT is scheduler-independent | ✓ | ✓ | ✗ GC pauses | ✓ but hidden abstractions |
| **Memory safety (CAN buf parsing)** | ✗ Manual only | ✗ Manual only | ✗ Manual only | ✓ Ownership model | ✓ SPARK proof | ✗ | ✗ Arduino String uses malloc |
| **IEC 61508 tool qualification** | ~ AVR-GCC: none; IAR/GHS/AC6: SIL 3–4 on STM32 | ~ Same as C | ~ Same as C (FreeRTOS kernel: uncertified; SafeRTOS: SIL 3) | ~ Ferrocene: SIL 2 certified, SIL 3 acceleration (ARM only) | ✓ GNAT Pro: IEC 61508 T3 (highest) since 2020 | ✗ | ✗ AVR-GCC, no cert |
| **ISO 26262 tool qualification** | ~ IAR/GHS/AC6: ASIL D on STM32; AVR-GCC: none | ~ Same | ~ Same + SafeRTOS: ASIL D | ~ Ferrocene: ASIL B certified, ASIL D acceleration | ✓ GNAT Pro: TCL3 ASIL D since 2020 | ✗ | ✗ |
| **MCP2515 CAN library** | ✓ MCP_CAN / Sandeep C lib | ✓ arduino-mcp2515, MCP_CAN | ✓ Same (portable with care) | ~ mcp2515 crate (community, no_std) | ~ Manual or port needed | ✗ | ✓ MCP_CAN out-of-box |
| **ATmega2560 support** | ✓ AVR-GCC native | ✓ | ✓ Tight: 8 KB SRAM, stack overflow risk | ✗ nightly Rust only; not safety-rated | ~ Supported but "less than atmega128x"; Zero Footprint runtime only | ~ CircuitPython: no native port for ATmega | ✓ Native |
| **STM32 support** | ✓ HAL / LL / SPL | ✓ | ✓ | ✓ stm32-rs HAL (stable embedded-hal 1.0, Jan 2024) | ✓ GNAT Pro ARM-ELF, Ada_Drivers_Library | ~ MicroPython STM32 port exists | — |
| **Interrupt latency guarantee** | ✓ Deterministic, cycle-accurate | ✓ | ~ FreeRTOS adds ~10–50 µs; irrelevant at 100 ms timescale | ✓ Zero-cost abstractions, same as C | ✓ | ✗ | ~ Hidden overhead in framework |
| **MISRA compliance possible?** | ✓ MISRA C:2012 — mature checker support (Helix QAC, Parasoft) | ~ MISRA C++:2023 — checker support still maturing in 2025 | ~ Same; FreeRTOS kernel itself has MISRA deviations | ✗ No MISRA Rust standard exists | — SPARK proofs supersede MISRA in rigor | ✗ | ✗ Arduino libs violate MISRA C Rule 21.3 (malloc), Dir 4.1, Dir 4.6 |
| **Static analysis tools** | ✓ Helix QAC, Parasoft, Polyspace, PC-lint Plus | ~ Same tools, partial C++:2023 coverage | ~ Same | ~ `cargo clippy`, `cargo audit`, Kani verifier (bounded model checker) | ✓ GNATprove (SMT-based, proves absence of runtime errors) | ✗ | ✗ |
| **Code size / RAM footprint** | ✓ Minimal | ✓ Minimal (+vtable if used) | ~ FreeRTOS kernel: ~400–600 B RAM + ~100–500 B per task stack | ✓ Zero-cost; size comparable to C | ~ Zero Footprint runtime strips tasking; comparable to C | ✗ Large interpreter overhead | ✓ Thin wrappers, nearly identical to C++ |
| **Learning curve (team)** | ✓ Universal embedded skill | ✓ Already the team's C++ | ✓ Small API surface for FreeRTOS tasks | ✗ Steep: ownership, lifetimes, embedded toolchain | ✗✗ Steep: syntax, Ada OOP, proof annotations | ✓ Easiest | ✓ Easiest |

---

## Key Questions Answered

### Q1: For a simple watchdog + CAN monitor on ATmega2560, is C++ (Arduino) adequate?

**Adequate to prototype; not adequate for a safety argument.**

The Arduino C++ framework violates MISRA C Rule 21.3 (dynamic memory allocation via `String` class), Dir 4.1, and Dir 4.6. `avr-libc` PROGMEM macros violate Rule 1.2. No qualified toolchain exists for AVR-GCC (AVR-GCC has no ISO 26262 or IEC 61508 certificate from any body). Self-qualifying AVR-GCC as TCL 3 under ISO 26262-8 Clause 11 requires producing seven formal documents (Qualification Plan, Safety Manual, Test Bench, Qualification Report, etc.) — a person-months effort that is never economically justified for ATmega.

**Verdict:** Use C++ / Arduino for rapid prototyping and benchtop validation only. Before the cart moves under its own power, migrate the safety MCU to STM32 with a qualified toolchain and plain C.

---

### Q2: Is Rust worth the learning curve for this specific use case?

**Not yet, for this project.**

Rust's safety advantages (ownership model eliminates buffer overflows at compile time) are real. The Ferrocene qualified toolchain is real (TUV SUD, IEC 61508 SIL 2 certified, SIL 3 acceleration). The STM32 HAL ecosystem is production-grade (embedded-hal 1.0, January 2024).

However:
- AVR (ATmega2560) requires nightly Rust — a hard blocker for any certified work
- No MISRA Rust standard exists; regulatory bodies still reach for MISRA C
- Ferrocene is commercial (subscription) and covers ARM targets, not AVR
- The team learning curve is steep and would delay shipping safety-critical features

**Verdict:** Rust on STM32 with Ferrocene is a credible future path (ASIL B–D) but adds toolchain complexity today. File as "evaluate when STM32 upgrade happens." For now, C with MISRA C:2012 on STM32 delivers the same safety outcomes with less friction.

---

### Q3: What does IEC 61508 say about tool qualification for C vs C++ vs Ada?

IEC 61508-3 Annex D (normative for SIL 2+) requires compiler tool qualification at Tool Class T3 — the highest level. This means producing or procuring: Tool Qualification Plan, Safety Manual, Validation Test Suite, Qualification Report, and configuration-managed version records.

| Toolchain | IEC 61508 Qualification Status |
|---|---|
| IAR EWARM (C/C++, ARM) | T3 / SIL 3 — TUV SUD pre-qualified package |
| Green Hills MULTI (C/C++, ARM) | SIL 4 — TUV NORD + exida |
| Arm Compiler 6 FuSa (C/C++, ARM) | SIL 3 — TUV SUD |
| GNAT Pro (Ada/SPARK/C, ARM) | T3 (highest) — qualified Feb 2020, TUV SUD |
| Ferrocene (Rust, ARM) | SIL 2 certified; SIL 3 acceleration — TUV SUD |
| AVR-GCC (C/C++, AVR) | **None** — no certificate from any body |
| arm-none-eabi-gcc (free, ARM) | **None** |

For C++ specifically, **exceptions and RTTI must be disabled** at the compiler level (MISRA C++:2008 Rule 15-0-1 and 18-1-1). Virtual functions are restricted. Templates require per-instantiation coverage. MISRA C++:2023 checker support is still immature as of 2025.

**Practical implication:** C with MISRA C:2012 + Helix QAC or Parasoft + IAR/GHS/AC6 toolchain is the fastest path to a defensible IEC 61508 safety case on STM32.

---

### Q4: If upgrading to STM32, does that change the language recommendation?

**Yes — it opens the door to a real safety argument.**

The STM32 upgrade changes the picture fundamentally:

| Aspect | ATmega2560 | STM32 (Cortex-M4/M7) |
|---|---|---|
| Hardware MPU | None | Yes — required for ISO 26262 ASIL B+ |
| Qualified C toolchain | None | IAR/GHS/AC6: ASIL D |
| Qualified Ada toolchain | Partial (less support, no ASIL) | ASIL D (GNAT Pro TCL3) |
| Qualified Rust toolchain | None (nightly only) | Ferrocene ASIL B/D |
| Lockstep execution | None | On some variants (e.g., STM32H7RS) |

Recommendation on STM32: **plain C, MISRA C:2012, IAR EWARM** for the safety MCU. This gives you a pre-packaged TCL 3 tool qualification dossier and mature static analysis tool support. If the team already knows C++ bare-metal, it is usable with exceptions/RTTI off and dynamic allocation banned, but C is a simpler compliance target.

---

### Q5: FreeRTOS vs bare-metal for the safety MCU?

**Bare-metal, specifically for this safety MCU.**

The safety MCU's job is narrow: kick a hardware WDT, monitor E-stop GPIO, arbitrate CAN priority. All three fit cleanly in an ISR + main loop without an RTOS. Adding FreeRTOS:

- Introduces an uncertified scheduler (standard FreeRTOS has no IEC 61508 certificate; GitHub issue #906 open since 2023)
- Adds 400–600 B RAM overhead on a device already tight at 8 KB
- Makes worst-case execution time analysis harder, not easier
- Requires SafeRTOS (WITTENSTEIN, SIL 3 / ASIL D — commercial) for a formal safety argument

FreeRTOS is appropriate on the **main compute MCU** (task scheduling, sensor fusion). The safety MCU should stay bare-metal with a hardware-only WDT as the last line of defence.

If the safety MCU grows complex enough to need task separation, switch to STM32 + SafeRTOS (not FreeRTOS) for the certified path.

---

## RECOMMENDATION

### Immediate (ATmega2560 on hand)

Write in **plain C** (not Arduino C++). Remove the Arduino framework entirely. Use:
- `avr-libc` directly for register access
- `mcp_can` or a minimal MCP2515 SPI driver in C
- Hardware WDT via `wdt.h` (`wdt_enable(WDTO_250MS)`)
- MISRA C:2012 as a coding standard; enforce with **PC-lint Plus** (available, lower cost than Helix QAC)
- Accept that this is **not formally certifiable** (no qualified AVR-GCC toolchain); treat it as a development prototype

This is enough to prove the concept and validate timing. Do not ship to end users on this platform.

### Production / Certifiable (STM32 upgrade path)

**Language:** C  
**Compiler:** IAR EWARM or Arm Compiler 6 FuSa (pre-qualified TCL 3 / ASIL D package)  
**Standard:** MISRA C:2012 (all mandatory rules; use a deviation process for advisory rules)  
**Static analysis:** Helix QAC (Perforce) or Parasoft C/C++test — both TUV SUD-qualified  
**RTOS:** None on safety MCU (bare-metal ISR loop); FreeRTOS only on the main compute MCU  
**MCU target:** STM32F4 or STM32H7 (Cortex-M4/M7 with MPU)

If the team wants **Rust** on STM32: use Ferrocene (commercial) + `stm32f4xx-hal` / `stm32h7xx-hal`. This is a viable ASIL B–D path but adds toolchain procurement time.

If the team wants **Ada/SPARK** on STM32: use GNAT Pro + GNATprove. TCL3-qualified, ASIL D feasible, formal proof of absence of runtime errors is available. Highest assurance but steepest learning curve.

---

## Minimum Safe Implementation

This is the floor — what the safety MCU must do regardless of language choice. Implement exactly this, nothing more.

```c
/*
 * Safety MCU — minimum implementation (C, bare-metal, ATmega2560 or STM32)
 * shortcut: AVR-GCC is unqualified; migrate to STM32+IAR for production cert
 */

/* --- 1. Hardware watchdog timer (last line of defence) --- */
// ATmega: wdt_enable(WDTO_250MS) in init; wdt_reset() in main loop
// STM32:  IWDG_Init(IWDG_Prescaler_32, 1000) for ~250 ms window
// Rule: wdt_reset() must only fire after ALL checks pass. Never reset unconditionally.

/* --- 2. E-stop GPIO monitor --- */
// Poll or ISR on dedicated input pin (active-low, pulled-up)
// On assert: immediately drive BRAKE_ENABLE and THROTTLE_DISABLE outputs
// Debounce in hardware (RC filter); no software debounce delay on safety path

/* --- 3. CAN heartbeat watchdog --- */
// Expect CAN heartbeat from main compute MCU every N ms (configurable, default 50 ms)
// Use a countdown timer (hardware timer ISR, not delay())
// On timeout: assert E-stop output independently of GPIO monitor

/* --- 4. CAN priority arbitration backup --- */
// If main MCU stops sending valid CAN frames:
//   - Safety MCU asserts its own CAN BRAKE message at highest priority (11-bit ID 0x001)
//   - Only one CAN controller should be ACTIVE at a time (use a MUX or MCU selection pin)

/* --- 5. Startup self-test --- */
// Before enabling drive power:
//   a. Verify E-stop GPIO reads safe
//   b. Verify CAN bus loopback test passes (MCP2515 loopback mode)
//   c. Verify WDT is running (read MCUSR / RCC_CSR flags)
//   d. Drive SAFE_STATE output LOW until all checks pass
// If any check fails: assert FAULT output and spin forever (do not kick WDT)

/* --- 6. Interrupt latency budget (100 ms window) --- */
// ISR for E-stop pin:   < 10 µs (immediate GPIO drive, no CAN in ISR)
// CAN heartbeat timer:  fires every 10 ms; check counter; assert if 5 consecutive misses
// WDT kick:            only in main loop after all checks pass, never in ISR
// Total worst-case:    main loop iteration < 20 ms leaves 5x margin on 100 ms budget
```

### Checklist Before First Drive Test

- [ ] Hardware WDT configured and confirmed reset source (check MCU reset-cause register on startup)
- [ ] E-stop GPIO tested: physically pulling pin low halts drive output within one main loop iteration
- [ ] CAN heartbeat timeout tested: power-cycling main compute MCU confirms safety MCU asserts brake within N+10 ms
- [ ] No `delay()` calls anywhere on the safety MCU (use hardware timers)
- [ ] No dynamic memory allocation (`malloc`, `new`, Arduino `String`) anywhere in the binary
- [ ] `volatile` on all shared variables between ISR and main loop
- [ ] Stack usage measured (ATmega: fill with known pattern; check high-water mark)
- [ ] Fault output verified: a failed self-test must leave the drive permanently disabled until power cycle

---

## Language Verdict Summary

| Language | ATmega2560 verdict | STM32 verdict | Use in this project |
|---|---|---|---|
| **C (bare-metal)** | Prototype only (no qualified toolchain) | Production-ready (IAR/GHS/AC6 ASIL D) | **Yes — recommended for production** |
| **C++ bare-metal (no RTTI/ex)** | Prototype only | Usable with C-compatible subset | Acceptable if team prefers it |
| **C++ + FreeRTOS** | Too tight (8 KB SRAM) | Main compute MCU only | No on safety MCU |
| **Rust no_std** | Hard no (nightly-only AVR) | Viable (Ferrocene ASIL B–D) | Future option on STM32 |
| **Ada / SPARK** | Partial (Zero FP runtime only, no ASIL) | Best-in-class formal verification, ASIL D | Only if formal proof required |
| **MicroPython** | No | No | No — eliminate immediately |
| **Arduino "language"** | Dev/bench only | N/A | Prototype only, never production |

---

## Sources

- Ferrocene qualified Rust toolchain: https://ferrocene.dev/en/
- AdaCore GNAT Pro ISO 26262 / IEC 61508 qualification: https://www.adacore.com/press/iso-26262
- EE Journal Ada qualification coverage: https://www.eejournal.com/industry_news/adacore-toolchain-for-ada-spark-and-c-now-qualified-for-iso-26262-and-iec-61508/
- GNATprove User's Guide: https://docs.adacore.com/spark2014-docs/html/ug/en/gnatprove.html
- SafeRTOS (WITTENSTEIN, SIL 3 / ASIL D): https://www.highintegritysystems.com/safertos/
- FreeRTOS safety certification issue (open): https://github.com/FreeRTOS/FreeRTOS-Kernel/issues/906
- IAR EWARM functional safety: https://www.iar.com/products/requirements/functional-safety/
- Arm Compiler 6 FuSa: https://developer.arm.com/Tools%20and%20Software/Arm%20Compiler%20for%20Functional%20Safety
- Helix QAC MISRA: https://www.perforce.com/products/helix-qac
- Parasoft C/C++test: https://www.parasoft.com/products/parasoft-c-ctest/
- stm32f4xx-hal (embedded-hal 1.0): https://github.com/stm32-rs/stm32f4xx-hal
- avr-hal (Rust AVR, nightly): https://github.com/Rahix/avr-hal
- MDPI FreeRTOS vs bare-metal (2026): https://www.mdpi.com/2079-9292/15/21/4915
- IEEE STM32 FreeRTOS comparative study: https://ieeexplore.ieee.org/document/11281353
- MISRA C: https://www.misra.org.uk/misra-c/
- MISRA C++:2023: https://www.misra.org.uk/misra-cpp/

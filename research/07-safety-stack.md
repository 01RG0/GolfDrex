# Safety Stack: Hardware-Independent Safety Systems for Autonomous Golf Cart

**Date:** 2024-12-24  
**Version:** 1.0  
**Scope:** AEB, hardware watchdog, E-Stop relay, stopping distance, functional safety standards, manual override, CAN heartbeat, black-box logging

> **Design principle:** Every safety mechanism in this document is INDEPENDENT of the AI stack (Linux, ROS2, GolfDrex neural network). Safety functions must operate correctly when the AI stack is frozen, crashed, or absent.

---

## Priority Ordering

```
E-Stop (physical) > Fixed-Logic AEB (FPGA) > GolfDrex AI > Mission Planner
```

| Priority | Mechanism | Latency | Independence |
|----------|-----------|---------|--------------|
| 1 | Physical E-Stop relay | <5 ms (relay coil) | Fully hardware, no software |
| 2 | Fixed-Logic AEB (FPGA) | <1 μs (combinational) | FPGA fabric, no CPU |
| 3 | Hardware watchdog | <100 ms (timeout window) | External IC or PS WDT |
| 4 | GolfDrex AI command | ~50–100 ms (inference) | Linux + ROS2 |
| 5 | Mission Planner | ~100–500 ms | Linux + ROS2 |

---

## Operating Modes

```
INIT → MANUAL ⇄ AUTO
            ↓          ↓
         SAFE_STOP ← FAULT
```

| State | Throttle | Brakes | AI Active | Notes |
|-------|----------|--------|-----------|-------|
| INIT | Off | Engaged | No | Power-on; self-test |
| MANUAL | Driver | Driver | No | Pedal/steering override active |
| AUTO | AI | AI | Yes | Full autonomous |
| SAFE_STOP | Off | Engaged | Suspended | AEB/watchdog triggered; hold until cleared |
| FAULT | Off | Engaged | Killed | Latching fault; requires physical key reset |

---

## AEB Fixed-Logic FPGA Implementation

### Design Rationale

A CPU-based AEB (Linux kernel, ROS2 node) can be delayed by scheduling jitter, kernel preemption, or a crashed process. An FPGA state machine in the PL (Programmable Logic) of the Zynq executes in combinational/registered logic — reaction time is bounded by sensor interface latency, not software.

### Sensor Interface

**Preferred sensors:**
- **Ultrasonic (HC-SR04 / JSN-SR04T):** Range 2 cm–4 m, ~10 ms measurement cycle, digital trigger/echo pulses — easy GPIO interface on FPGA
- **LiDAR (TF-Mini Plus, Benewake):** UART/I2C output at 100 Hz, 0.1–12 m, more reliable in outdoor lighting — use UART RX in PL fabric
- **Recommended:** 4× ultrasonic (front bumper corners, 45° spread) + 1× forward LiDAR for redundancy

**Zone model (revised — based on real measured braking data, see `gap-04-braking-data.md`):**

> **Previous 1.5 m / 3.0 m zones were calibrated for μ=0.35 (dry rye-grass), which does not apply to wet turf.** Real measured data:
> - Wet rye-grass: μ=0.21–0.24 → **4.3–4.8 m** stopping distance at 15 km/h
> - Worst case (wet clover): μ=0.17 → **5.8 m**
> - Real brake-by-wire cart (MDPI 2025): 5.63 m from 10 km/h (not 15) with 1.1 s system latency
> - Standard flyback-diode suppression: 100 ms contactor drop-out (+0.42 m at 15 km/h)
> - **Fix contactor suppression:** Use diode + series Zener/TVS → drops to 10–30 ms

```
  |<---- WARNING zone 8.0 m ---->|<-- HARD STOP zone 6.0 m -->|<-- IMPACT 0 m
  |                               |                              |
[ cart front ]       At 15 km/h (4.17 m/s), wet turf
```

| Zone | Distance (≤15 km/h) | Distance (≤10 km/h) | Action |
|------|---------------------|---------------------|--------|
| WARNING | 6.0 m – 8.0 m | 3.0 m – 5.0 m | WARN + decelerate |
| HARD STOP | 0 m – 6.0 m | 0 m – 3.0 m | Assert AEB_STOP |

> These are minimum recommended starting values. **Calibrate on your actual brake hardware before competition.** The 6 m figure uses μ=0.21 and 0.15 s system latency; if your system latency exceeds 0.5 s (likely without PREEMPT_RT kernel), add another 1–2 m of margin.

### Verilog State Machine

```verilog
// aeb_fsm.v — Automatic Emergency Braking, PL-side hard logic
// Inputs: obstacle distances from sensor decoders (registered at sensor rate)
// Outputs: aeb_stop (active-high, latching until cleared), warn (non-latching)
// shortcut: single forward sensor shown; replicate for rear/side, or when to upgrade

module aeb_fsm #(
    parameter WARN_DIST_CM   = 800,   // 8.0 m at ≤15 km/h (was 3.0 m — UNSAFE on wet turf)
    parameter STOP_DIST_CM   = 600,   // 6.0 m at ≤15 km/h (was 1.5 m — UNSAFE on wet turf)
    // shortcut: use speed-adaptive thresholds via PS AXI register writes for multi-speed; upgrade when speed sensing is added
    parameter SENSOR_TIMEOUT = 20_000 // 200 ms @ 100 MHz = no-pulse fault
)(
    input  wire        clk,
    input  wire        rst_n,          // async reset, active-low
    input  wire [15:0] dist_cm,        // from sensor decoder; 0xFFFF = invalid
    input  wire        dist_valid,     // strobes high one cycle when new measurement ready
    input  wire        aeb_clear,      // PS asserts to clear latched stop (after safe resume)
    output reg         aeb_stop,       // → brake relay, motor contactor disable
    output reg         warn,           // → AI warning input
    output reg         sensor_fault    // sensor timeout or invalid reading
);

    // State encoding
    localparam S_CLEAR   = 2'd0;
    localparam S_WARN    = 2'd1;
    localparam S_STOP    = 2'd2;
    localparam S_FAULT   = 2'd3;

    reg [1:0]  state;
    reg [17:0] timeout_cnt;   // counts clocks since last valid pulse

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state        <= S_FAULT;      // safe default on reset
            aeb_stop     <= 1'b1;
            warn         <= 1'b0;
            sensor_fault <= 1'b1;
            timeout_cnt  <= 0;
        end else begin
            // Sensor timeout counter
            if (dist_valid)
                timeout_cnt <= 0;
            else if (timeout_cnt < SENSOR_TIMEOUT)
                timeout_cnt <= timeout_cnt + 1;

            case (state)
                S_CLEAR: begin
                    aeb_stop     <= 1'b0;
                    warn         <= 1'b0;
                    sensor_fault <= 1'b0;
                    if (timeout_cnt >= SENSOR_TIMEOUT)
                        state <= S_FAULT;
                    else if (dist_valid && (dist_cm == 16'hFFFF))
                        state <= S_FAULT;
                    else if (dist_valid && (dist_cm <= STOP_DIST_CM))
                        state <= S_STOP;
                    else if (dist_valid && (dist_cm <= WARN_DIST_CM))
                        state <= S_WARN;
                end

                S_WARN: begin
                    warn         <= 1'b1;
                    aeb_stop     <= 1'b0;
                    sensor_fault <= 1'b0;
                    if (timeout_cnt >= SENSOR_TIMEOUT)
                        state <= S_FAULT;
                    else if (dist_valid && (dist_cm <= STOP_DIST_CM))
                        state <= S_STOP;
                    else if (dist_valid && (dist_cm > WARN_DIST_CM))
                        state <= S_CLEAR;
                end

                S_STOP: begin
                    aeb_stop     <= 1'b1;   // latching — must be cleared by PS
                    warn         <= 1'b1;
                    sensor_fault <= 1'b0;
                    // Only leave STOP if PS explicitly clears AND obstacle gone
                    if (aeb_clear && dist_valid && (dist_cm > WARN_DIST_CM))
                        state <= S_CLEAR;
                end

                S_FAULT: begin
                    aeb_stop     <= 1'b1;   // fail-safe: brakes on
                    sensor_fault <= 1'b1;
                    warn         <= 1'b1;
                    // Recover only when fresh valid reading arrives and PS clears
                    if (aeb_clear && dist_valid && (dist_cm != 16'hFFFF))
                        state <= S_CLEAR;
                end
            endcase
        end
    end
endmodule
```

**Key properties:**
- `aeb_stop` defaults HIGH on reset (fail-safe)
- Sensor timeout (200 ms by default) transitions to S_FAULT → brakes engaged
- S_STOP is latching: PS software must assert `aeb_clear` AND the obstacle must actually be gone
- Combinational output registration keeps glitch-free assertion

### FPGA Integration on Zynq (ZynqBerry / PYNQ / custom)

```
PL fabric:
  HC-SR04 echo GPIO → ultrasonic_decoder.v → dist_cm[15:0]
  TF-Mini UART RX   → lidar_uart_rx.v      → dist_cm[15:0]  (choose one or mux)
  aeb_fsm.v         → aeb_stop GPIO pin    → brake relay coil
                    → warn GPIO pin         → AXI-GPIO register (readable by PS)

PS (ARM Cortex-A9):
  Reads warn and sensor_fault via AXI-GPIO
  Writes aeb_clear via AXI-GPIO
  Publishes to ROS2 /safety/aeb_status topic
```

**Timing:** At 100 MHz PL clock, combinational paths settle in <10 ns. With registered outputs, the latency from `dist_valid` strobe to `aeb_stop` asserted is 1 clock cycle = 10 ns. Practical limit is sensor measurement cycle (~10 ms ultrasonic, ~10 ms LiDAR at 100 Hz).

### References / Further Reading

- Xilinx UG585: Zynq-7000 SoC Technical Reference Manual, Ch. 29 (GPIO)  
  https://www.xilinx.com/support/documentation/user_guides/ug585-Zynq-7000-TRM.pdf
- Benewake TF-Mini Plus Datasheet (UART interface)  
  https://www.benewake.com/en/tfminiplus.html
- HC-SR04 Application Note — trigger/echo timing  
  https://cdn.sparkfun.com/datasheets/Sensors/Proximity/HCSR04.pdf

---

## Hardware Watchdog Design

### Purpose

If the AI stack (Linux, ROS2, GolfDrex) freezes or crashes, a heartbeat stops. The watchdog must cut throttle/brake-enable within a bounded timeout — typically 100 ms for a golf cart.

### Option A: Zynq PS Built-in Watchdog Timer (WDT)

The Zynq-7000 has a System Watchdog Timer (SWDT) in the PS (ARM side). It is always-on when configured and resets the entire SoC if not pet. This is a full chip reset, not a targeted motor-disable, so it requires careful boot sequencing.

**Configuration (bare-metal or Linux `watchdog` driver):**

```c
// Pseudo-register writes for SWDT (see UG585 §39)
// WDT_ZMR (Mode Register)
XWDTPS_ZMR_OFFSET  = (XWDTPS_ZMR_WDEN_MASK |   // enable
                       XWDTPS_ZMR_RSTEN_MASK);   // reset on expire (not just IRQ)

// WDT_CCR (Counter Control)
// Set prescaler and counter to get ~100 ms timeout
// At 111 MHz PS clock: 111e6 * 0.1 = 11.1M counts
// Prescaler = 4096 → 11.1M/4096 ≈ 2710 counter value
XWDTPS_CCR_OFFSET = (XWDTPS_CCR_CLKSEL_4096 | 2710);
```

After WDT expires, PS resets → PL outputs go to their reset state → `aeb_stop = 1` (since FPGA resets fail-safe). This is effective but means the cart loses all control for the ~2 s FPGA+PS boot time. Acceptable for SAFE_STOP; not ideal for a smooth transition.

**Better approach on Zynq:** Use the WDT interrupt (not reset) to assert a PL GPIO that drives the motor contactor relay. The PS interrupt fires 1 period before reset, allowing a clean shutdown.

### Option B: Dedicated External Watchdog IC (Recommended for SIL)

External watchdog ICs are independent of the SoC entirely — SoC hang does not affect them.

**Recommended parts:**

| IC | Vcc | Timeout | WDI Input | Output | Notes |
|----|-----|---------|-----------|--------|-------|
| Maxim MAX706 | 5 V | 1.6 s (fixed) | Active-high pulse | RESET, WDO | Simple, cheap; fixed timeout |
| TI TPS3813 | 1.8–5.5 V | 100–1600 ms (resistor-set) | Active-high pulse | RESET | Adjustable via RT pin |
| TI TPS3851 | 1.8–5.5 V | 50–1600 ms | Window WD | RESET | Window watchdog catches runaway |
| Maxim DS1232 | 5 V | 150/600/1200 ms (pin-select) | Active-high pulse | RESET, TOL | Power supervisor + WDT |

**TPS3813 wiring for 100 ms timeout:**

```
                 Zynq GPIO_WDI_KICK
                        │
            ┌───────────┴────────────┐
            │   TPS3813              │
   3.3V ──→ │ VDD              WDI  │←── Zynq GPIO (100 kHz pulse)
            │                        │
   RT  ──[RT_res]──GND              │
            │  (22 kΩ ≈ 100 ms)     │
            │                   RESET│──→ MOSFET gate → contactor coil enable
            └────────────────────────┘

RT timeout formula (TPS3813): t_WD = 6.0 × RT (kΩ) × 2.3 (ms/kΩ) ≈ RT × 13.8 ms
For 100 ms: RT = 100/13.8 ≈ 7.2 kΩ → use 6.8 kΩ standard value → ~94 ms
```

**Kick signal (Linux kernel driver or RT thread):**

```python
# /dev/gpiochip0, line WDI_KICK — must toggle every 50 ms (< 94 ms timeout)
import gpiod, time
chip = gpiod.Chip('gpiochip0')
wdi  = chip.get_line(WDI_LINE)
wdi.request(consumer='watchdog', type=gpiod.LINE_REQ_DIR_OUT)
while ros_node_alive():
    wdi.set_value(1); time.sleep(0.001)
    wdi.set_value(0); time.sleep(0.049)   # 50 ms period
# If this thread dies, WDI stays static → TPS3813 fires → contactor drops
```

**Motor contactor wiring (watchdog output):**

```
TPS3813 RESET (active-low) ──→ NOT gate ──→ N-channel MOSFET gate
                                              Drain → 24V contactor coil
                                              Source → GND
                                              Flyback diode across coil (1N4007)
```

When RESET fires low → MOSFET turns off → contactor coil de-energizes → main power to motor controller cut.

### Watchdog in State Machine Context

| State | WDI Kick | Contactor | Note |
|-------|----------|-----------|------|
| INIT | Yes | On | AI boots; watchdog must be kicked from BIOS/U-Boot or a bare-metal app |
| MANUAL | Yes | On | Low-level controller still runs |
| AUTO | Yes | On | GolfDrex process kicks WDI |
| SAFE_STOP | Yes | On | Cart stopped; motor idle; still kicking |
| FAULT | No | Off | AI killed; watchdog fires; contactor open |

**Boot sequencing note:** During Linux boot (up to 30 s), a bare-metal application on the second Cortex-A9 or a PL-based timer should kick the watchdog until the ROS2 node takes over. Use the Zynq's AMP (Asymmetric Multi-Processing) capability for this.

### References

- TI TPS3813 Datasheet: https://www.ti.com/lit/ds/symlink/tps3813.pdf  
- Maxim MAX706 Datasheet: https://www.analog.com/media/en/technical-documentation/data-sheets/MAX706-MAX713.pdf  
- Xilinx UG585 Ch. 39 (System Watchdog Timer): https://www.xilinx.com/support/documentation/user_guides/ug585-Zynq-7000-TRM.pdf  
- Linux kernel watchdog driver API: https://www.kernel.org/doc/html/latest/watchdog/watchdog-api.html

---

## Physical E-Stop Relay Wiring

### Concept

The mushroom button is wired into the **safety loop** — a 24 V DC circuit that holds the main motor contactor coil energized. Opening the circuit (button pressed, wire break) de-energizes the contactor, cutting motor power. This is a **hardwired NC (normally closed) series loop** — no microcontroller, no CAN bus, no software.

```
24V PSU (+) ──→ [E-Stop NC contact] ──→ [Safety Relay coil] ──→ PSU (-)
                        │                        │
                   Press button             Output K1 (NC)
                   → opens NC              de-energizes
                   → relay drops           → opens K1
                   → motor contactor off   → motor controller disabled
```

### Safety Relay Modules

Do not use a standard relay for E-Stop circuits — safety relays include:
- **Forced-guided (mirror) contacts** — welded contact detection
- **Cross-circuit monitoring** — detects short between NC contacts
- **Mandatory restart interlock** — requires deliberate reset, preventing auto-restart

**Recommended modules:**

| Module | Channels | Input | OSSD | Category |
|--------|----------|-------|------|----------|
| Pilz PNOZ s3 | 2 NC | 24 VDC | 2× safety relay out | Cat 3 / PLd |
| Phoenix Contact PSR-SCP-24DC/ESAM4 | 2 NC | 24 VDC | 2× relay | Cat 3 / PLd |
| SICK UE10-3OS | 1 NC / 1 NO | 24 VDC | 2× relay | Cat 4 / PLe |
| Schmersal SRB-E-301ST | 2 NC | 24 VDC | 2× relay + EDM | Cat 4 / PLe |

For a golf cart at ASIL-A/SIL-1 (see §5), **Cat 3 / PLd** is sufficient. If targeting SIL-2, use Cat 4.

### Full Wiring Diagram

```
                  ┌─────────────────────────────────────────────────────┐
                  │            24 VDC Safety Loop                       │
                  │                                                       │
 24V (+) ─────────┤                                                       │
                  │  ┌────────┐    ┌────────┐    ┌──────────────────┐   │
                  └──┤E-Stop 1├────┤E-Stop 2├────┤ Safety Relay     │   │
                     │(NC)    │    │(NC)    │    │ (Pilz PNOZ s3)   │   │
                     └────────┘    └────────┘    │                   │   │
                     (mushroom)    (optional      │ K1  K2  (N/C)   │   │
                      front)        rear)         │  │    │          │   │
                                                  └──┼────┼──────────┘   │
                                                     │    │               │
                                        ┌────────────┘    └──────────┐   │
                                        ↓                             ↓   │
                                 Motor Contactor              Brake actuator
                                 coil (NC path)               enable (NC path)
                                 (Curtis 1232/1234            (spring-apply
                                  or similar)                  solenoid brake)
 24V (-) ─────────────────────────────────────────────────────────────────┘
```

**Wire gauge:** 1.5 mm² (16 AWG) minimum for 24 V control wiring. Use red for +24 V, blue for 0 V, yellow/green for safety loop.

### Mushroom Button Specification

- **Type:** 40 mm mushroom, turn-to-release (not push-to-release — prevents accidental restart)
- **Contact block:** 1 NC (Normally Closed) + 1 NO (Normally Open) for EDM (External Device Monitoring)
- **IP rating:** IP65 minimum (outdoor golf course)
- **Standard:** EN ISO 13850, IEC 60947-5-5
- **Recommended:** Schneider XB5AS8445 (40 mm, turn-release, 1NC+1NO, IP65)

### Contactor Selection

| Parameter | Value |
|-----------|-------|
| Main contact rating | ≥ motor peak current (e.g., 400 A for 48 V golf cart) |
| Coil voltage | 24 VDC |
| Contact type | Normally Open (NO) main contacts — open when coil de-energized |
| Application | Curtis Instruments 1232SE, or Albright SW80 series |

**Flyback protection:** Always place a 1N4007 (or TVS diode) across contactor coil to suppress inductive kickback when coil de-energizes.

### Restart Interlock

After E-Stop is released (mushroom twist-released), the safety relay must be manually reset by a separate momentary RESET button — not automatic. This prevents the cart from lurching when the obstacle is removed.

```
RESET button (NO) ──→ Safety relay S1 (reset input)
   → relay re-energizes K1, K2
   → contactor closes
   → system transitions FAULT → INIT
```

### References

- Pilz PNOZ s3 Datasheet: https://www.pilz.com/en-INT/products/safetyrelays/pnoz-s-setrange  
- Phoenix Contact PSR-SCP-24DC/ESAM4: https://www.phoenixcontact.com/en-us/products/safety-relay-psr-scp-24dc-esam-4-pt-2900458  
- IEC 60947-5-5: Electrical accessories — Emergency stop devices with mechanical latching function  
- EN ISO 13850:2015: Safety of machinery — Emergency stop function — Principles for design

---

## Stopping Distance Calculations

### Physics Model

For a vehicle with combined regenerative and friction braking:

```
v₀ = initial speed
a  = deceleration (negative)
d  = stopping distance = v₀² / (2a)
t  = stopping time = v₀ / a
```

### Golf Cart Parameters

| Parameter | Value | Source |
|-----------|-------|--------|
| Nominal speed | 15 km/h = 4.17 m/s | Design spec |
| Max speed | 20 km/h = 5.56 m/s | Typical golf cart |
| Vehicle mass | ~500 kg (cart + 2 passengers) | Typical Club Car DS |
| Tire type | Golf cart pneumatic 18×8.5-8 |  |
| Road surface | Concrete path / turf |  |

### Braking Deceleration

**Friction coefficient (μ):**
- Dry concrete: μ ≈ 0.7
- Wet turf: μ ≈ 0.3–0.4
- Dry turf: μ ≈ 0.5

**Maximum deceleration (dry concrete, full braking):**
```
a_max = μ × g = 0.7 × 9.81 = 6.87 m/s²  (~0.7 g)
```

**Practical deceleration (combined regenerative + friction, typical 48V system):**
- Regen braking alone: ~0.1–0.2 g (limited by motor regeneration capacity)
- Friction brake (drum/disc on rear axle): ~0.4–0.5 g
- Combined: **~0.5 g = 4.9 m/s²** (conservative design value)

**Conservative (wet turf):**
```
a_wet = 0.35 × 9.81 = 3.43 m/s²  (~0.35 g)
```

### Stopping Distances

| Speed | a = 0.5g (4.9 m/s²) | a = 0.35g (3.43 m/s²) | Reaction (200 ms) added |
|-------|---------------------|----------------------|------------------------|
| 10 km/h (2.78 m/s) | 0.79 m | 1.13 m | 0.79 + 0.56 = **1.35 m** |
| 15 km/h (4.17 m/s) | **1.77 m** | **2.54 m** | 1.77 + 0.83 = **2.60 m** |
| 20 km/h (5.56 m/s) | 3.15 m | 4.51 m | 3.15 + 1.11 = **4.26 m** |

> **Note:** 200 ms reaction time accounts for: AEB assertion (10 ms sensor cycle) + relay coil pickup (5 ms) + brake actuator response (up to 150 ms for hydraulic; 50 ms for electric disc).

### AEB Zone Derivation

**At 15 km/h design speed, worst-case (wet turf + 200 ms reaction):**
```
d_total = d_reaction + d_braking
        = (4.17 × 0.200) + (4.17² / (2 × 3.43))
        = 0.83 + 2.54
        = 3.37 m
```

**Safety factor of 1.5× → AEB trigger distance = 3.37 × 1.5 ≈ 5.0 m (WARNING zone)**  
**Minimum AEB hard-stop zone = 3.37 m at 15 km/h**

> The 1.5 m AEB zone in §1 is calibrated for 10 km/h operation. If cart operates at full 15 km/h, extend STOP zone to 3.5 m and WARNING zone to 5.0 m.

### Speed-Adaptive Zones (Recommended)

```
STOP_DIST_CM = max(150, (speed_kmh²) × 8)   // empirical fit, 10 km/h → 150 cm, 15 km/h → 180 cm
WARN_DIST_CM = STOP_DIST_CM × 2
```

This requires the FPGA to receive a speed estimate from the PS (via AXI register) and update thresholds dynamically.

### References

- Braking distance physics: standard kinematics; d = v²/(2a)
- Club Car DS specifications: https://www.clubcar.com/en-us/golf/precedent  
- Golf cart braking studies: ANSI/OPEI B71.9-2014 (Off-Road Work Machines)  
- Tire friction coefficients: SAE J2246 (Antilock Brake Systems)

---

## Safety Standards (ISO 26262 / IEC 61508)

### Applicable Standards

| Standard | Domain | Applicability |
|----------|--------|--------------|
| ISO 26262:2018 | Road vehicles, functional safety | Nominally applies to road vehicles; golf carts on private land may fall outside scope but it is the best reference |
| IEC 61508:2010 | General functional safety (E/E/PE systems) | Directly applicable to any safety-related electrical system |
| ISO 13849-1:2015 | Safety of machinery, control systems | Applies to the E-Stop and safety relay circuit |
| IEC 62061:2015 | Safety of machinery, electrical systems | Alternative to 13849 for complex systems |
| ANSI/OPEI B71.9-2014 | Off-road work machines | Golf carts on private property |

### ASIL / SIL Determination

**ISO 26262 ASIL (Automotive Safety Integrity Level):** ASIL A through D, determined by risk parameters:

| Parameter | Golf Cart Assessment |
|-----------|---------------------|
| Severity (S) | S2 (severe injury possible, not life-threatening at <15 km/h) |
| Exposure (E) | E3 (medium probability; golf course use, not every minute) |
| Controllability (C) | C2 (most drivers can control manually) |

**ASIL = ASIL-A** (using ISO 26262 risk graph: S2/E3/C2 → ASIL-A)

> At speeds ≤ 20 km/h with driver-present override, ASIL-A is widely accepted. If the cart operates in crowded public areas or carries passengers without a driver present, re-evaluate to ASIL-B.

**IEC 61508 SIL (Safety Integrity Level):**

| SIL | PFH (Probability of Failure per Hour) | Demand rate |
|-----|---------------------------------------|-------------|
| SIL 1 | 10⁻⁶ to 10⁻⁵ | Low demand |
| SIL 2 | 10⁻⁷ to 10⁻⁶ | Low demand |

Golf cart safety function → **SIL 1** minimum; **SIL 2** if unattended or public-facing.

### ASIL Decomposition

For this architecture, the safety functions are **decomposed** to lower ASIL elements:

```
ASIL-A (overall system)
    ├── E-Stop relay (hardware, Cat 3/PLd)       → SIL 1 by itself
    ├── FPGA AEB state machine (pure hardware)   → SIL 1 by itself
    └── Hardware watchdog IC                     → SIL 1 by itself

Redundancy of three independent mechanisms → SIL 2 / ASIL-B coverage
```

### Key IEC 61508 / ISO 26262 Requirements for This Design

1. **Independence:** Each safety function (E-Stop, AEB, watchdog) must fail independently.  
2. **Fail-safe state:** Every safety output must default to the safe state (brakes on, contactor off) on power loss or communication failure.  
3. **Diagnostic coverage:** Sensor faults (ultrasonic timeout) must be detected and trigger safe state.  
4. **Common cause failure (CCF):** E-Stop relay, AEB relay, and watchdog relay must be on physically separate contactors or at least separate relay coils.  
5. **Proof test interval:** Safety functions must be tested periodically. For SIL 1 at low demand: 10 years maximum proof test interval.

### ISO 13849 for the E-Stop Circuit

The E-Stop relay wiring (§3) using a Pilz PNOZ s3 achieves **Category 3, PL d** (Performance Level d):
- Two-channel architecture (K1, K2)
- Forced-guided contacts
- Cross-monitoring via EDM (External Device Monitoring) on the K1/K2 auxiliary contacts

**To verify:** Use the SISTEMA software tool (free, from IFA Germany) to calculate PL with your specific relay MTTF data.

### References

- ISO 26262-1:2018: Road vehicles — Functional safety, Part 1: Vocabulary  
  https://www.iso.org/standard/68383.html
- IEC 61508-1:2010: Functional Safety of E/E/PE Safety-related Systems  
  https://www.iec.ch/publication/5515
- ISO 13849-1:2015: Safety of machinery — Safety-related parts of control systems  
  https://www.iso.org/standard/69883.html
- SISTEMA tool (IFA): https://www.dguv.de/ifa/praxishilfen/practical-solutions-machine-safety/software-sistema/index.jsp
- Low-speed vehicle functional safety overview (SAE J3018):  
  https://www.sae.org/standards/content/j3018_201803/

---

## Manual Override Priority

### Design Principle

A human driver pressing the accelerator pedal or turning the steering wheel must immediately disable AI throttle/steering commands. This is the highest-priority software-level override (below the hardware E-Stop).

### Detection Methods

**Accelerator pedal:**

```
Pedal pot → ADC (12-bit) → Threshold comparator (>5% deflection = human input)
           → DRIVER_ACCEL flag in safety register
```

**Steering wheel:**
- **Torque sensor** (preferred): detects driver torque on column, threshold ~0.5 N·m
- **Encoder delta**: if steering encoder moves faster than AI command rate, assume human input
- **Force sensor**: strain gauges on steering column

### Priority Logic (FPGA or MCU, NOT AI CPU)

```verilog
// manual_override.v — implemented in PL, not in Linux
// If driver input detected, assert MANUAL_OVERRIDE, suppress AI command

always @(posedge clk) begin
    if (driver_accel_pct > PEDAL_THRESHOLD ||
        driver_steer_torque > STEER_THRESHOLD) begin
        manual_override   <= 1'b1;
        ai_throttle_en    <= 1'b0;   // suppress AI throttle command
        ai_steer_en       <= 1'b0;   // suppress AI steer command
        mode              <= MODE_MANUAL;
    end else begin
        manual_override   <= 1'b0;
        // AI commands allowed only when no driver input
    end
end
```

### Mode Transition Rules

```
Any state + DRIVER_INPUT → MANUAL (immediate, within 1 PL clock)
MANUAL + NO_DRIVER_INPUT for 2 s + AI_READY → AUTO (require deliberate re-enable)
MANUAL + E-Stop pressed → SAFE_STOP
MANUAL + AEB triggered → SAFE_STOP (AEB overrides driver in emergency)
```

**Important:** AEB still fires even in MANUAL mode — the driver cannot override the fixed-logic safety envelope.

### Anti-Lurch Measure

When transitioning AUTO → MANUAL, the AI may have a large throttle/steer command queued. The PL must zero-ramp the AI output over 100 ms before switching to driver input, to avoid a sudden jerk in the opposite direction.

### References

- SAE J3016: Taxonomy for driving automation systems  
  https://www.sae.org/standards/content/j3016_202104/
- ISO 26262-4: Product development at the system level (manual override requirements)  
  https://www.iso.org/standard/68386.html

---

## CAN Bus Heartbeat Design

### Heartbeat Frame Specification

A dedicated CAN frame is transmitted by each active node at a fixed interval. Any supervising node (or hardware watchdog logic) that does not receive the frame within the timeout window declares the sender dead.

**Recommended frame format:**

```
CAN ID (11-bit):  0x700 + Node_ID   (CANopen "Heartbeat Producer" convention)
DLC:              1 byte
Data[0]:          Node state byte
                  0x00 = Boot-up
                  0x04 = Stopped
                  0x05 = Operational (normal)
                  0x7F = Pre-operational

Example:
  GolfDrex AI node (ID=0x01): CAN ID = 0x701, Data = 0x05, period = 50 ms
  Mission Planner  (ID=0x02): CAN ID = 0x702, Data = 0x05, period = 100 ms
  Safety MCU       (ID=0x10): CAN ID = 0x710, Data = 0x05, period = 20 ms
```

This follows **CANopen CiA 301** heartbeat producer protocol — widely used in industrial and automotive systems, no license fee.

### Timeout Values

| Node | Transmit period | Supervision timeout | Action on timeout |
|------|----------------|---------------------|-------------------|
| GolfDrex AI | 50 ms | 150 ms (3× period) | Transition to SAFE_STOP |
| Mission Planner | 100 ms | 300 ms | Switch to fallback path |
| Safety MCU | 20 ms | 60 ms | FAULT state |
| Motor Controller | 10 ms | 30 ms | FAULT state |

**Rule:** Supervision timeout = 3× nominal period (tolerates 2 missed frames before action). Never use 1× — a single CAN bus error (bit error, overload) would trigger false E-Stop.

### Heartbeat Consumer Logic (in Safety MCU or FPGA)

```c
// heartbeat_monitor.c — runs on bare-metal Safety MCU (not Linux)
#define AI_NODE_ID     0x01
#define TIMEOUT_MS     150

uint32_t last_ai_hb_tick = 0;

void CAN_RxCallback(uint32_t id, uint8_t *data) {
    if (id == (0x700 + AI_NODE_ID) && data[0] == 0x05) {
        last_ai_hb_tick = get_tick_ms();  // reset timer
    }
}

void safety_tick_10ms(void) {
    if ((get_tick_ms() - last_ai_hb_tick) > TIMEOUT_MS) {
        // AI heartbeat lost — engage SAFE_STOP
        set_safe_stop_relay(ENGAGED);
        set_fault_flag(FAULT_AI_HEARTBEAT_LOST);
    }
}
```

### CAN Bus Hardware

| Specification | Value |
|---------------|-------|
| Bitrate | 500 kbit/s (automotive standard) |
| Termination | 120 Ω at each end of bus |
| Cable | Shielded twisted pair, ≤5 m in golf cart |
| Transceiver | TI SN65HVD230 or MCP2562 (3.3 V compatible) |
| Nodes | Zynq PS (MIO CAN controller), Safety MCU, Motor Controller |

### CAN Frame for State Machine Commands

In addition to heartbeat, a **safety command frame** should propagate the current mode:

```
CAN ID: 0x001 (highest priority)
DLC:    2
Data[0]: Current mode (0=INIT, 1=MANUAL, 2=AUTO, 3=SAFE_STOP, 4=FAULT)
Data[1]: Safety flags bitmask
           Bit 0: AEB_ACTIVE
           Bit 1: WATCHDOG_FAULT
           Bit 2: ESTOP_PRESSED
           Bit 3: DRIVER_OVERRIDE
           Bit 4: SENSOR_FAULT
Transmit period: 10 ms (100 Hz)
```

### References

- CANopen CiA 301 Application Layer and Communication Profile (heartbeat):  
  https://www.can-cia.org/can-knowledge/canopen/cia301/
- ISO 11898-1:2015: Road vehicles — CAN data link layer and physical signalling  
  https://www.iso.org/standard/63648.html
- TI SN65HVD230 Datasheet: https://www.ti.com/lit/ds/symlink/sn65hvd230.pdf

---

## Black-Box Data Logger

### Requirements

| Parameter | Specification |
|-----------|--------------|
| Log rate | 10 Hz normal, 100 Hz during safety events |
| Channels | state_vector, AI_probs (top-5), safety_override_flags, ECU_CAN_cmd, sensor readings |
| Storage | Circular buffer, 2 hours at 10 Hz; 10 minutes at 100 Hz |
| Persistence | Write to eMMC/SD on SAFE_STOP / FAULT (flush before power cut) |
| Synchronization | Hardware timestamp from PL counter (not system clock — no NTP jitter) |
| Integrity | CRC32 per record; write-once partition (no delete) |

### Data Schema (Binary, little-endian)

```c
// blackbox_record.h
#pragma pack(1)
typedef struct {
    uint64_t  hw_timestamp_ns;      // PL free-running 64-bit counter at 100 MHz
    uint8_t   mode;                 // INIT/MANUAL/AUTO/SAFE_STOP/FAULT
    uint8_t   safety_flags;         // bitmask (see §7 CAN frame)
    int16_t   throttle_cmd_pct;     // ECU command, -100 to +100 (regen to full)
    int16_t   steer_cmd_centideg;   // ECU command, -4500 to +4500 (centidegrees)
    int16_t   vehicle_speed_cmps;   // from wheel encoder, cm/s
    uint16_t  front_dist_cm;        // forward sensor
    uint16_t  fl_dist_cm;           // front-left sensor
    uint16_t  fr_dist_cm;           // front-right sensor
    float     ai_prob[5];           // top-5 softmax outputs from GolfDrex (20 bytes)
    uint16_t  ai_action_id;         // argmax action index
    int16_t   accel_x_mg;           // IMU X (milli-g)
    int16_t   accel_y_mg;           // IMU Y (milli-g)
    uint32_t  crc32;                // CRC of preceding bytes
} BlackboxRecord;  // 60 bytes per record
#pragma pack()
```

### Storage Sizing

```
10 Hz × 60 bytes = 600 bytes/s = 36 KB/min = 2.16 MB/hour
2 hours buffer → 4.3 MB circular buffer in RAM (safe for 512 MB Zynq DDR)

100 Hz burst (safety event) → 6 KB/s → flush to eMMC within 10 ms window using DMA
```

### Implementation: DMA + Circular Buffer

```c
// blackbox.c — runs in PS Linux (non-RT); critical flush runs in RT thread
#define BUF_RECORDS  72000   // 2 hours at 10 Hz

static BlackboxRecord ring[BUF_RECORDS];
static uint32_t write_idx = 0;

void blackbox_write(BlackboxRecord *rec) {
    rec->hw_timestamp_ns = pl_counter_read();   // AXI-mapped PL counter
    rec->crc32 = crc32(0, (uint8_t*)rec, sizeof(*rec) - 4);
    ring[write_idx % BUF_RECORDS] = *rec;
    __sync_fetch_and_add(&write_idx, 1);        // atomic increment
}

// Called on SAFE_STOP / FAULT — flush last N records to eMMC
void blackbox_flush(uint32_t last_n_records) {
    // Write from (write_idx - last_n_records) to write_idx, in order
    // Use O_SYNC | O_DIRECT to bypass kernel page cache — ensures physical write
    int fd = open("/dev/mmcblk0p3", O_WRONLY | O_SYNC);  // dedicated log partition
    // ... write records in order, checking CRC on each ...
}
```

### Hardware Timestamp (PL Counter)

```verilog
// pl_timestamp.v — 64-bit free-running counter, PS reads via AXI
module pl_timestamp (
    input  wire        clk,        // 100 MHz PL clock
    input  wire        rst_n,
    // AXI-lite slave (simplified)
    output reg  [63:0] timestamp
);
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) timestamp <= 64'd0;
        else        timestamp <= timestamp + 1;
    end
endmodule
// PS maps this via AXI-GP0; reads give nanosecond-resolution timestamp
// (1 count = 10 ns at 100 MHz)
```

### Pre-Flush Safety

A critical concern: when FAULT/SAFE_STOP occurs, main power may be cut by the E-Stop relay. The logger must flush before power is gone.

**Solution:**
1. The safety MCU outputs a POWER_WARNING signal 500 ms before cutting power (via a GPIO to Zynq PS)
2. Linux SIGPWR handler fires → flushes last 500 records → sync() → writes done
3. A 1 F supercapacitor (or small LiPo backup) on the Zynq power rail provides 2–3 s of backup power for the flush

### References

- FAA DFDR/CVR design principles (applicable concepts):  
  https://www.faa.gov/regulations_policies/advisory_circulars/index.cfm/go/document.information/documentID/22435
- Linux O_SYNC / O_DIRECT for reliable writes:  
  https://www.kernel.org/doc/html/latest/filesystems/ext4/index.html
- Xilinx PG065: AXI GPIO Product Guide (PS-PL GPIO bridge):  
  https://www.xilinx.com/support/documentation/ip_documentation/axi_gpio/v2_0/pg144-axi-gpio.pdf

---

## Key Findings & Recommendations

### Critical Findings

1. **AEB zone must scale with speed.** The 1.5 m fixed zone is safe only at ≤10 km/h. At 15 km/h on wet turf, the minimum stopping distance is 2.54 m (braking alone) + 0.83 m (reaction) = **3.37 m**. Update FPGA thresholds or implement speed-adaptive zones via PS register writes.

2. **Boot-time watchdog gap is real.** Linux takes 15–30 s to boot. During this window, no process kicks the hardware watchdog. Either: (a) add a bare-metal R5 application to kick the WDI during boot, or (b) configure U-Boot to kick the WDI and hand off. Failing this, the cart cannot power up without immediately triggering a watchdog reset.

3. **Safety relay mandatory for E-Stop.** A standard SPDT relay is NOT acceptable for a safety E-Stop circuit. Use a Pilz PNOZ s3 or equivalent Category 3 / PLd module with forced-guided contacts and cross-monitoring. This is a hard requirement per IEC 62061.

4. **AEB must fire even in MANUAL mode.** The driver cannot override the fixed-logic AEB. At 15 km/h, a human reaction time of ~300 ms adds 1.25 m to stopping distance — well beyond the AEB zone. The FPGA must assert `aeb_stop` regardless of the mode register.

5. **CAN heartbeat: 3× rule is non-negotiable.** Using 1× timeout will produce false SAFE_STOPs due to normal CAN bus errors (error frames, bit errors). Use 3× transmit period as the supervision timeout.

6. **Black-box flush needs backup power.** The supercapacitor (or small battery) on the logger circuit is not optional — without it, a sudden power cut from the E-Stop relay loses the last seconds of data, which are the most valuable for accident investigation.

### Architecture Summary

```
Physical Layer:
  Mushroom E-Stop (NC) → Pilz PNOZ s3 → Motor contactor coil (24V)

FPGA (PL) Layer:
  Ultrasonic/LiDAR → AEB FSM → aeb_stop GPIO → Motor contactor coil (parallel)
  PL watchdog timer → (backup if external IC fails)

Hardware Layer:
  TPS3813 WD IC ← Zynq GPIO kick ← Linux RT thread
  TPS3813 RESET → MOSFET → Motor contactor coil (parallel, 3rd path)

Software Layer:
  GolfDrex AI → CAN throttle/steer commands
  Mission Planner → waypoint commands
  Heartbeat monitor → mode state machine
```

### Recommended Implementation Order

1. Wire and test E-Stop relay (passive safety — always present)
2. Implement hardware watchdog IC on bench, verify timeout
3. Implement AEB FSM in Verilog, simulate with ModelSim/Vivado
4. Integrate AEB FSM in PL, test with real ultrasonic at bench
5. Implement CAN heartbeat in Safety MCU and GolfDrex node
6. Integrate black-box logger, verify flush behavior on simulated power cut
7. Stopping distance verification: bench-test at 10 km/h then 15 km/h with actual braking hardware
8. Functional safety assessment with SISTEMA tool against ISO 13849

### Open Questions / Risks

| Risk | Mitigation |
|------|-----------|
| Ultrasonic false positives from ground reflection | Mount sensors at 15–20° upward angle; use median filter over 3 readings |
| Contactor chatter if AEB is triggered repeatedly | Add 2 s hysteresis: AEB must be clear for 2 s before auto-reset |
| CAN bus single point of failure | Add a secondary CAN bus or a direct GPIO safety interlock |
| Zynq PL reset clears AEB outputs momentarily | Verify FPGA reset state drives `aeb_stop = 1` (failsafe); check IOB pull-up configuration |
| FAULT mode stuck (cannot reset) | Provide key-switch reset input; test reset path separately |

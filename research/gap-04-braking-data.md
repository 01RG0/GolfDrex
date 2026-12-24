# GAP-04: Braking / Stopping Distance — Real-World Data vs Analytical Model

**Purpose:** Validate or revise the analytical model (μ = 0.35, 580 kg, 0.15 s reaction, giving 3.37 m stopping distance at 15 km/h on wet turf) against measured data.

**Date compiled:** 2026-12-24  
**Status:** DRAFT — primary sources confirmed; contactor and regen g-values are estimates from datasheets/industry norms

---

## 1. Regulatory / Standards Stopping Distances

### 1.1 ANSI/OPEI Z130.1-2020 — Golf Car Safety and Performance

Source: OPEI (Outdoor Power Equipment Institute) ANSI/OPEI Z130.1-2020  
URL: https://opei-org.nyc3.cdn.digitaloceanspaces.com/opei/media/production/documents/ANSIOPEIZ130.1-2020.pdf  
**STATUS: PRIMARY SOURCE — PDF extracted directly**

The standard specifies two separate brake performance thresholds. All distances are measured from the **point of service brake application** (i.e., no reaction time included).

**Clause 8.6.4.1 — Service Brake Performance (normal, cold brakes):**

| Speed | Stopping distance limit (braking only) | Implied min deceleration |
|-------|----------------------------------------|--------------------------|
| 15 km/h (4.17 m/s) | d = 0.012 × 15² = **2.70 m** | 3.22 m/s² = **0.33 g** |
| 24 km/h (6.67 m/s) (legal max) | d = 0.012 × 24² = **6.91 m** | 3.22 m/s² = **0.33 g** |

Formula (verbatim from standard, §8.6.4.1):
> Stopping Distance (in meters) = 0.012 V² (V in km/h)

**Clause 8.6.4.2 — Service Brake Fade (hot brakes after fade cycle):**

Minimum average deceleration: **0.28 g explicitly stated** in the standard text.

| Speed | Stopping distance limit (braking only) |
|-------|----------------------------------------|
| 15 km/h | d = 0.0144 × 15² = **3.24 m** |
| 24 km/h | d = 0.0144 × 24² = **8.29 m** |

Formula (verbatim from standard, §8.6.4.2):
> Stopping Distance (in meters) = 0.0144 V² (V in km/h)

**Key takeaway:** The standard's minimum performance floor for a golf car in normal condition is **0.33 g**. After brake fade it drops to **0.28 g**. These are test-surface (level paved) values, not grass.

---

### 1.2 ANSI/OPEI B71.9 — Multipurpose Off-Highway Utility Vehicles (MOHUVs)

This standard is for UTVs/ATVs, not golf cars. The fade-test formula (0.0144V²) appears in both standards. Not directly applicable to this project; listed for reference only.

---

### 1.3 FMVSS No. 500 — Low Speed Vehicles (LSVs)

LSVs are road-legal at 25–35 mph (40–56 km/h). Most golf carts operating on-course are **not** FMVSS 500 vehicles. NHTSA's research database (via SAE International TRID) contains peer-reviewed studies including "Braking hazards of golf cars and low speed vehicles" (Accident Analysis & Prevention, 2006, doi:10.1016/j.aap.2006.03.012) and "A parametric study of golf car and personal transport vehicle braking stability and their deficiencies" (AAP, 2009). Both PDFs are paywalled; numeric values not confirmed from primary source for this report.

From the 2006 study abstract as indexed: tested two-wheel vs. four-wheel brake golf cars, found two-wheel brake designs meet ANSI Z130.1 numerically but exhibit yaw instability. No measured stopping distance numbers were extractable from the abstract alone.

---

## 2. Measured Friction Coefficients — Grass / Turf Surfaces

### 2.1 Cenek, Jamieson & McLarin — Locked-Wheel Braking Tests on Grass

Source: "Frictional Characteristics of Roadside Grass Types," Safer Roads Conference (NZ)  
URL: https://saferroadsconference.com/wp-content/uploads/2016/05/Peter-Cenek-Frictional-Characteristics-Roadside-Grass-Types.pdf  
**STATUS: PRIMARY SOURCE — PDF extracted directly**  
**Method:** Non-ABS car (Hyundai Sonata) doing locked-wheel stops from 35–45 km/h, instrumented with VeriCom VC2000 accelerometer. Braking distance and average coefficient recorded.

**Table 4 from the paper — Locked-Wheel Braking Friction Coefficients:**

| Grass surface | μ (dry) | μ (wet) | Stop dist dry from 40 km/h | Stop dist wet from 40 km/h |
|---|---|---|---|---|
| White clover | 0.21 | 0.17 | 30 m | 37 m |
| Rye-grass (long) | 0.36 | 0.21 | 17 m | 30 m |
| Rye-grass (short) | 0.38 | 0.24 | 17 m | 26 m |

**MEASURED** (not estimated). Stopping distances from locked-wheel tests are consistent with the friction coefficients via v²/(2μg) — verified independently.

**Notes from the paper:**
- These are average coefficients over the full slide-to-stop (not peak slip values).
- Soil hardness affects result: tests were on hard, dry ground. Soft/waterlogged turf may show higher friction due to material build-up in front of wheels.
- White clover gives ~60% of rye-grass braking friction in dry conditions.
- Reference table (Noon, 1994) lists "wet, grassy field" = 0.35 as a general average — the actual locked-wheel tests confirm this is on the high end; wet rye-grass measured 0.21–0.24.

**Golf-course context:** Golf courses are predominantly rye-grass or similar turf grasses. White clover (μ_wet = 0.17) represents worst case. Rye-grass wet (μ = 0.21–0.24) is the representative conservative design value.

---

## 3. Measured Stopping Distance — Autonomous Golf Cart

Source: "A Practical Study of an Autonomous Electric Golf Cart for Inter-Building Passenger Mobility," MDPI Applied Sciences, 2025  
URL: https://www.mdpi.com/2076-3417/15/21/11779  
**STATUS: PRIMARY SOURCE — page fetched directly**

| Parameter | Measured value |
|---|---|
| Operating speed (straight) | 10 km/h |
| Average stopping distance from obstacle detection | **5.63 m** |
| Average deceleration (braking phase only) | **1.55 m/s² = 0.158 g** |
| Total system response time (sensor → vehicle stopped) | ~1.8 s |
| Brake system | Brake-by-wire actuator (Club Car Precedent platform) |
| Surface | Not specified (paved path inferred from context) |

**Key implication:** The 5.63 m stopping distance from 10 km/h (not 15 km/h) already exceeds the project's modeled 3.37 m at 15 km/h. The measured system deceleration (0.158 g) is **4.4× lower** than the analytical model (0.35 g × 9.81 = 3.43 m/s²). This is likely due to brake-by-wire actuator delay and limited brake authority, not pure friction limits.

Reverse-engineering the response:
- v = 10 km/h = 2.778 m/s
- With 0.158 g deceleration: braking-only distance = v²/(2×1.55) = 2.49 m
- System response distance = 5.63 − 2.49 = 3.14 m
- Implied response time = 3.14 / 2.778 = **1.13 s** (latency from detection to brake engagement)

This confirms that **system latency dominates stopping distance**, far more than friction coefficient in an AEB scenario.

---

## 4. E-Stop Contactor Opening Time

### 4.1 Albright SW200 Series — DC Contactor

Source: Albright International SW200 Datasheet  
URL: https://www.albrightinternational.com/wpcms/wp-content/uploads/2020/06/SW200-Data-Sheet.pdf  
**STATUS: PRIMARY SOURCE — PDF extracted directly**

The SW200 is the most common DC contactor used in 48V/72V golf cart drivetrains (Club Car, E-Z-GO, Yamaha all use Albright or equivalent).

| Parameter | Value |
|---|---|
| Coil voltage available | 6–240 V DC |
| Typical Pull-In Time (N/O contacts to close) | **40 ms** |
| Drop-Out Time WITHOUT suppression | **10 ms** |
| Drop-Out Time WITH diode suppression | **100 ms** |
| Drop-Out Time with diode + resistor | **30 ms** |
| Drop-Out Voltage Range | 10–20% of rated coil voltage |

**MEASURED spec** (from Albright datasheet; "typical" values, not worst-case).

**Critical finding for AEB design:**

If the main contactor coil circuit uses a flyback diode for microcontroller protection (which is standard practice), the contactor will NOT open for approximately **100 ms** after the e-stop command is issued. During this time the motor controller remains powered and regen braking may still be active, but the drive command is removed.

Distance traveled during 100 ms contactor delay at 15 km/h:
> 4.167 m/s × 0.100 s = **0.417 m additional** vs. instantaneous cutoff

If instead using diode + resistor suppression: 30 ms delay → 0.125 m extra.  
If no suppression (not recommended for MCU-driven coils): 10 ms → 0.042 m extra.

**Recommendation:** Use diode + resistor (Zener or TVS + series resistor) suppression for the AEB contactor coil. This limits coil spike to a safe level while keeping drop-out time to ~30 ms. Pure diode suppression should be avoided in safety-critical e-stop paths.

---

## 5. Regenerative Braking Contribution

**STATUS: ESTIMATED — no measured g-values found in accessible primary sources**

Regen braking in a 48V golf cart motor controller (Curtis, GE, Alltrax, etc.) produces a braking torque only on the driven rear wheels. Key constraints:

- Regen output is proportional to motor back-EMF × current limit → drops rapidly as speed decreases.
- At 15 km/h (low speed) the back-EMF is low; regen contribution is significantly reduced compared to highway speeds.
- Battery state of charge (SoC) affects regen: at high SoC, the controller limits regen current to avoid overcharging.

Industry-typical values (from application notes and forum data, not measured lab tests):
- Peak regen deceleration (downhill, 20–25 km/h, good SoC): 0.05–0.15 g
- At 15 km/h on flat ground: approximately **0.03–0.08 g**

The MDPI autonomous golf cart study measured 0.158 g total deceleration (brake-by-wire + regen combined). If regen contributed 0.05 g, mechanical braking was ~0.11 g — indicating a significantly underperforming brake actuator.

**For AEB design:** Do not rely on regen as primary emergency stopping force. Regen can supplement mechanical braking but its contribution is variable and speed-dependent. Model it as 0 g contribution in worst-case safety calculations.

---

## 6. Cross-Check: Back-Calculating Stopping Distances

### At 15 km/h (v = 4.167 m/s)

| Scenario | μ or deceleration | Braking distance | + 0.15 s reaction | Total stopping distance |
|---|---|---|---|---|
| **Project model (wet turf μ = 0.35)** | 3.43 m/s² | 2.53 m | +0.63 m | **3.16 m** (project reports 3.37 m with ~0.05 s brake lag) |
| ANSI Z130.1 normal minimum (0.33 g) | 3.24 m/s² | 2.68 m | +0.63 m | **3.31 m** |
| ANSI Z130.1 fade minimum (0.28 g) | 2.75 m/s² | 3.16 m | +0.63 m | **3.79 m** |
| Wet rye-grass measured μ = 0.24 | 2.35 m/s² | 3.68 m | +0.63 m | **4.31 m** |
| Wet rye-grass worst μ = 0.21 | 2.06 m/s² | 4.21 m | +0.63 m | **4.84 m** |
| Wet white clover worst μ = 0.17 | 1.67 m/s² | 5.21 m | +0.63 m | **5.84 m** |
| Autonomous system measured (extrapolated from 10 km/h data) | 1.55 m/s² | 5.60 m | +0.63 m | **6.23 m** |

Note: "reaction" column uses the project's 0.15 s figure throughout. The autonomous system already includes ~1.13 s system latency in its measured 5.63 m figure; the extrapolation to 15 km/h is approximate.

---

## 7. Revised AEB Threshold Recommendation

The project's current analytical model uses μ = 0.35 and labels it "wet turf." From actual locked-wheel braking tests, μ = 0.35 corresponds to **dry rye-grass**, not wet. Wet rye-grass measures μ = 0.21–0.24.

**The 3.37 m figure does NOT hold up for wet conditions on a golf course.**

Recommended AEB trigger distance, conservatively:

| Condition | Recommended min AEB trigger distance |
|---|---|
| Design (wet rye-grass μ = 0.24, 0.15 s system latency, 30 ms contactor) | **4.6 m** |
| Conservative (wet rye-grass μ = 0.21, 0.15 s latency, 100 ms contactor) | **5.4 m** |
| Worst case (white clover wet μ = 0.17 or degraded brakes, 100 ms contactor) | **6.5 m** |

Add a 1.5× safety margin for pedestrian safety (unpredictable targets, sensor latency uncertainty):
> **Recommended AEB trigger zone: 6–8 m at 15 km/h**

If the system decelerates to 8 km/h before the trigger zone, the reduced-speed analysis gives more margin. A two-stage AEB (warning at 10 m, hard brake at 6 m) is consistent with these numbers.

---

## 8. VALIDATION STATUS

**Does the 3.37 m analytical figure hold up?**

**NO — it is optimistic by approximately 25–44% for the stated "wet turf" condition.**

| Claim | Assessment |
|---|---|
| μ = 0.35 is "wet turf" | INCORRECT — measured wet rye-grass μ = 0.21–0.24; μ = 0.35 matches dry rye-grass |
| 3.37 m total stopping distance at 15 km/h, wet turf | UNSAFE AS DESIGN LIMIT — real wet turf gives 4.3–5.8 m |
| 0.15 s reaction/system latency | PLAUSIBLE for a software-only estimate but the MDPI study measured ~1.1 s actuator latency on a real brake-by-wire system; warrants hardware measurement |
| Contactor response accounted for | NOT MODELED — adds 10–100 ms depending on suppression circuit; at 15 km/h adds 0.04–0.42 m |
| Regen contribution modeled | NOT INCLUDED — conservative and appropriate for worst case |
| ANSI Z130.1 brake minimum (0.28–0.33 g) vs model (0.35 g) | Model exceeds standard floor — consistent on dry/hard surfaces but not achievable on wet grass |

**Action items:**
1. Revise wet-turf μ from 0.35 to 0.21–0.24 (measured rye-grass wet values) in the AEB stopping distance model.
2. Measure actual brake actuator latency on the physical cart — the 0.15 s assumption may be 7× too optimistic per the MDPI system.
3. Add contactor drop-out time (10–100 ms) to the system latency budget.
4. Increase AEB trigger distance from ~3.4 m to **at least 6 m** at 15 km/h.
5. Avoid pure diode suppression on e-stop contactor coil; use diode + series resistor or Zener to keep drop-out ≤ 30 ms.

---

## 9. Sources

| # | Source | URL | Type |
|---|---|---|---|
| 1 | ANSI/OPEI Z130.1-2020, Golf Cars — Safety and Performance Specifications | https://opei-org.nyc3.cdn.digitaloceanspaces.com/opei/media/production/documents/ANSIOPEIZ130.1-2020.pdf | Standard (PDF extracted) |
| 2 | Cenek, Jamieson & McLarin, "Frictional Characteristics of Roadside Grass Types," Safer Roads Conference | https://saferroadsconference.com/wp-content/uploads/2016/05/Peter-Cenek-Frictional-Characteristics-Roadside-Grass-Types.pdf | Academic (PDF extracted) |
| 3 | MDPI Applied Sciences 2025, "A Practical Study of an Autonomous Electric Golf Cart for Inter-Building Passenger Mobility" | https://www.mdpi.com/2076-3417/15/21/11779 | Academic (page fetched) |
| 4 | Albright International SW200 DC Contactor Datasheet | https://www.albrightinternational.com/wpcms/wp-content/uploads/2020/06/SW200-Data-Sheet.pdf | Manufacturer spec (PDF extracted) |
| 5 | "Braking hazards of golf cars and low speed vehicles," Accident Analysis & Prevention 2006 | https://www.sciencedirect.com/science/article/abs/pii/S0001457506000790 | Academic (paywalled; abstract only) |
| 6 | "A parametric study of golf car and personal transport vehicle braking stability," AAP 2009 | https://www.sciencedirect.com/science/article/pii/S0001457509000852 | Academic (paywalled; abstract only) |
| 7 | Noon (1994) friction coefficient table as cited in Cenek et al. | (cited within source 2) | Standard reference table |

---

*Measured = from actual physical test with instrumentation cited. Estimated = derived from datasheet typical values, analytical model, or industry norms without direct test citation.*

# Safety System Failure Mode Analysis
# GolfDrex Autonomous Golf Cart — FPGA AEB + TPS3813 Watchdog + Pilz PNOZ s3 E-Stop + CAN Heartbeat

**Date:** 2026-12-24  
**Revision:** 1.0  
**Scope:** Failure modes and mitigations for every layer of the hardware-independent safety stack.  
**Safety target:** ASIL-A / SIL-1 (single zone); SIL-2 achieved via three independent mechanisms.

> Cross-reference: `../07-safety-stack.md` for nominal design.

---

## 1. Master Failure Table

Each row: ID · failure scenario · failure mode (how it manifests) · which layer it bypasses · severity · and the fix.

| ID | Layer | Failure Scenario | Failure Mode | Bypasses | Sev | Mitigation |
|----|-------|-----------------|--------------|----------|-----|------------|
| **AEB-01** | AEB sensor | Ultrasonic: wet ground specular reflection | Beam strikes wet tarmac at grazing angle, echoes off distant surface; appears as obstacle at wrong range, triggers AEB constantly | AEB intended to work | High | Temporal filter: require obstacle in ≥3 consecutive scans (75 ms at 25 ms cycle). Cross-validate with LiDAR (see AEB-02); if LiDAR clear, suppress ultrasonic trigger. |
| **AEB-02** | AEB sensor | LiDAR: raindrops detected as obstacles | 40-100% false point density at 0.5–5 m in heavy rain (> 20 mm/hr); "rain wall" triggers AEB | AEB intended to work | High | Reflectivity threshold: discard returns below ~10% peak intensity — rain returns are low-reflectivity. DBSCAN clustering: reject clusters with < 5 points (rain scatter is diffuse). Temporal decay: accumulate 3–5 frames; rain returns are frame-uncorrelated. |
| **AEB-03** | AEB FSM | Threshold too tight for competition checkpoint | STOP_DIST_CM = 600 triggers when passing through a narrow gate 4 m wide; cart brakes when competitor 5.5 m ahead | Operational | Med | Speed-adaptive threshold: at < 5 km/h use a narrower zone (150–200 cm). PS writes AXI register `STOP_DIST_CM` based on current GPS speed. Add a "slow creep" mode for narrow-passage navigation at < 3 km/h with minimal AEB threshold. |
| **AEB-04** | AEB sensor | Sensor cable disconnected; FPGA in wrong state | `dist_valid` never asserts; `timeout_cnt` reaches `SENSOR_TIMEOUT` after 200 ms → S_FAULT → `aeb_stop = 1` | None — this is **correct** fail-safe behavior | Low | No change needed. FPGA FSM correctly catches this. Confirm `SENSOR_TIMEOUT` is ≤ 200 ms in production bitstream. |
| **AEB-05** | AEB FSM | AEB latches and PS cannot assert `aeb_clear` | PS Linux process crashes or AXI bus stalls; `aeb_clear` stuck LOW; cart permanently stopped | PS (ARM) recovery | Med | Add a PS health watchdog on the PL side: if PS has not toggled an `aeb_clear_alive` AXI register within 1 s, PL auto-releases the latch **only if** `dist_cm > WARN_DIST_CM`. This is a 2-condition release (PS alive AND obstacle gone), not an auto-reset that defeats safety. |
| **AEB-06** | AEB / PS | Speed-adaptive threshold stale: PS fails to write AXI register | PS writes register once at boot then crashes; thresholds remain at boot values regardless of speed; at 15 km/h with 150 cm threshold, braking is too late on wet turf | Speed adaptation | High | Fallback: encode the worst-case threshold (600 cm, wet turf, 15 km/h) as the FPGA `parameter` default. PS can only *loosen* the threshold (for slow speed / narrow passage) — if PS dies, threshold reverts to conservative. Never allow PS to tighten below the physics minimum. |
| **WD-01** | Watchdog | Kick thread dies; ROS2 node still running (zombie thread) | Thread `watchdog_kick` exits on unhandled exception; ROS2 node continues to publish stale navigation commands; `WDI` GPIO goes static; TPS3813 fires after one timeout window | ROS2 node health | Crit | Use a thread death monitor: main process joins the kick thread with a timeout < WD timeout; if join succeeds, the thread died → main process kills itself → watchdog fires. Alternatively: integrate `sd_notify(WATCHDOG=1)` via systemd watchdog and set `WatchdogSec=0.08s` in the unit file — systemd kills the process if it goes unresponsive even if the thread is running but blocked. |
| **WD-02** | Watchdog | Boot-time gap: watchdog fires before Linux is up | U-Boot jumps to kernel; kernel decompresses (1–4 s on Kria KV260); no process is kicking WDI; TPS3813 fires → contactor drops → system resets in a boot loop | Boot sequence | Crit | Phase 1 (U-Boot): add `wdt start` command and bit-bang GPIO kick in `bootcmd` script every 50 ms through the entire boot. Phase 2 (Linux kernel): configure kernel `wdt_kick` driver to load as a built-in (`y` not `m`) with early-initcall priority so it kicks before userspace starts. Phase 3: set `TIMEOUT` resistor to allow worst-case boot (measure on KV260; typically 8–12 s) during commissioning, then tighten to 100 ms after ROS2 is running. See §4.1 for the full boot handoff procedure. |
| **WD-03** | Watchdog | TPS3813 RT resistor drifts with temperature | At 85°C junction, a 6.8 kΩ 1% resistor (100 ppm/°C) drifts ±0.6% → timeout shifts ±0.57 ms. At 1% resistor + ±10% nominal tolerance, worst-case timeout = 94 × 0.9 = 84.6 ms (shorter than intended). Kick period of 50 ms stays within this, but barely. | Timing margin | Low | Use a 0.1% tolerance, low-tempco resistor (< 25 ppm/°C) for RT. Keep kick period at 50% of nominal timeout (50 ms of 100 ms). Re-verify at temperature extremes (0°C, 60°C ambient) during validation. |
| **WD-04** | Watchdog | Watchdog fires during legitimate computation spike | GolfDrex inference at 60 Hz spikes CPU to 100% for 120 ms; kick thread preempted; TPS3813 fires; cart stops mid-route | Operational | Med | Run the kick thread at RT priority (`SCHED_FIFO`, priority 90) under PREEMPT_RT kernel. Allocate it to an isolated CPU core (`taskset`). With PREEMPT_RT, a 120 ms inference spike on the inference cores cannot preempt the RT kick thread on its isolated core. Verify: `cyclictest` on the kick core should show < 1 ms latency jitter at 100% CPU load. |
| **WD-05** | Watchdog | Watchdog and contactor wired wrong: contactor stays energized after RESET | MOSFET gate driven from TPS3813 RESET (active-low) without an inverter; MOSFET conducts when RESET asserts (gate = 0 → NMOS off → actually safe, unless wired as PMOS). Common error: using PMOS or relay wired backwards. | Motor cut | Crit | Verify at bench: force TPS3813 RESET by removing WDI toggle; confirm contactor coil voltage drops to 0 V within 20 ms. Add this as a mandatory pre-flight power-on test in the INIT state self-test sequence. |
| **ES-01** | E-Stop relay | Contact welding: relay stuck closed, E-Stop doesn't cut power | High inrush (motor locked-rotor) welds main contacts; mushroom pressed; coil de-energizes; contacts stay closed; motor still live | E-Stop entire function | Crit | Use force-guided (mirror) contacts per IEC 60947-5-1 Annex L — welded main contact physically prevents NC aux from closing. EDM feedback loop: wire NC aux of each power contactor in series → Pilz PNOZ s3 EDM input (terminals Y1/Y2 depending on model). Safety relay checks EDM closed before each restart. If aux stays open, relay refuses to re-energize and latches FAULT. |
| **ES-02** | E-Stop relay | Coil fails open: relay drops power spontaneously | PNOZ s3 coil develops open circuit (solder joint fatigue, vibration); K1/K2 de-energize without an E-Stop press; motor power cut suddenly mid-route | Operational — but this is a **safe** fail (brakes engage) | Low | This is a fail-safe failure. No mitigation required for safety; motor will stop. For operational continuity: use two independent safety relay modules in series (one is PNOZ s3; second is a TPS3813 watchdog relay). Both must be healthy for motor to run — independent failure modes. |
| **ES-03** | E-Stop relay | Reset requires deliberate press — operator forgets → cart stuck | After AEB or watchdog event, safety relay latched in FAULT; operator clears obstacle but forgets to press RESET button on relay; cart stuck indefinitely | Operational | Low | Software reminder: ROS2 node reads EDM feedback (via AXI-GPIO) and publishes a persistent `"PRESS PHYSICAL RESET"` alert on the operator console if the safety relay has been in FAULT state for > 5 s. Sound an audible buzzer. Procedure card attached to the cart dash. |
| **ES-04** | E-Stop relay | Multiple E-Stop buttons: one NC contact fails open → safety loop always broken | Second mushroom button (rear of cart) has a failed-open NC contact; 24 V loop is permanently broken; safety relay refuses to energize; cart cannot operate | Operational | Med | EDM per button: wire the NC-open-circuit failure into the diagnostics. Use a button with 1 NC + 1 NO contacts; monitor the NO contact independently (should be open when button is released, closed when pressed). If NO shows "open" when button is released for > 1 s → button contact failure → alert. This is a diagnostic, not a protection; primary protection is that the cart fails safe. |
| **ES-05** | E-Stop relay | Restart interlock bypassed by holding RESET too long | PNOZ s3 requires a momentary NO pulse on the RESET input; if the operator holds the RESET button closed beyond the relay's reset window, some relay models auto-restart in an undefined state. This can be exploited intentionally or accidentally. | Restart interlock | Med | Confirm PNOZ s3 datasheet behavior: the s-series requires a rising edge, not a held contact. Add a 500 ms monoshot (RC circuit or small MCU) on the RESET line so it cannot be held — the relay sees only a 500 ms pulse regardless of how long the button is pressed. |
| **CAN-01** | CAN heartbeat | Heartbeat missing due to bus load, not node death | CAN bus at 95% utilization (large telemetry frames from Mission Planner); heartbeat message (0x700 + node ID) repeatedly collides or delayed past deadline; monitor declares node dead; unnecessary E-Stop | Heartbeat reliability | Med | Assign heartbeat messages the highest CAN arbitration priority (lowest ID value). Reserve IDs 0x001–0x010 for safety messages. Set Mission Planner and telemetry to IDs > 0x400. Use CAN FD if bus load is structurally high: 8 Mbit/s data phase with 500 kbit/s arbitration phase. Monitor bus utilization; keep safety messages below 10% of bus capacity. |
| **CAN-02** | CAN bus | E-Stop CAN frame (0x001) doesn't reach motor controller (bus-off) | Motor controller CAN node enters bus-off (TEC > 255) due to wiring fault or termination issue; application-level E-stop command never received; motor keeps running | CAN-based E-Stop | Crit | CAN-based E-Stop is **not sufficient alone**. The hardware E-Stop relay (ES) must cut motor power directly — CAN frame is a redundant notification only. The safety relay loop is wired in hardware and does not depend on the CAN bus. For the CAN node: disable auto bus-off recovery (`restart-ms 0` in SocketCAN); on bus-off detection, trigger the hardware E-Stop GPIO immediately. |
| **CAN-03** | CAN bus | Priority inversion: AEB frame queued behind large telemetry frame | Motor controller processes a 1500-byte Mission Planner waypoint frame; AEB stop command (8 bytes, ID 0x002) enqueued behind it; 15 ms delay; cart travels 6.9 cm extra at 15 km/h | AEB latency | Low | CAN IDs provide hardware-level priority arbitration. As long as AEB frame ID (0x002) is lower than Mission Planner frame ID (> 0x400), AEB wins arbitration on every bit arbitration cycle. No software action needed; this is CAN's built-in priority. However, verify at bench: transmit a stream of 0x400 frames at 95% bus load while transmitting 0x002 frames; measure latency with oscilloscope. |
| **CAN-04** | CAN / motor ctrl | Motor controller ignores CAN command (in local/fault mode) | Curtis 1234 (or similar) controller has a "local mode" or fault code that suspends CAN remote control; throttle remains at last value; AEB CAN stop command discarded | CAN stop command | Crit | Verify controller behavior during commissioning: inject a CAN stop command while controller is in fault mode; confirm motor output behavior. Mitigation: the hardware E-Stop relay (ES-01) cuts the motor controller's supply voltage directly — this works regardless of motor controller software state. CAN commands are a belt; hardware relay is the suspenders. |

---

## 2. Defense-in-Depth Layer Map

This diagram shows, for each failure scenario, which safety layer catches it. An "O" means that layer is the primary catch; a "·" means partial or backup catch; "✗" means that layer does not help.

```
                           ┌────────────────────────────────────────────────────────────────────┐
                           │                     SAFETY LAYERS                                   │
                           │                                                                      │
Failure                    │  FPGA AEB FSM  │  TPS3813 WDT  │  PNOZ E-Stop  │  CAN Monitor     │
───────────────────────────┼────────────────┼───────────────┼───────────────┼──────────────────┤
AEB-01 (ultrasonic false+) │      O fix     │      ✗        │      ✗        │      ✗           │
AEB-02 (LiDAR rain false+) │      O fix     │      ✗        │      ✗        │      ✗           │
AEB-03 (threshold tight)   │      O fix     │      ✗        │      ✗        │      ✗           │
AEB-04 (sensor cable off)  │      O catch   │      ✗        │      ✗        │      ✗           │
AEB-05 (AEB latch stuck)   │      O fix     │      ·        │      ✗        │      ✗           │
AEB-06 (stale threshold)   │      O fix     │      ✗        │      ✗        │      ✗           │
───────────────────────────┼────────────────┼───────────────┼───────────────┼──────────────────┤
WD-01 (zombie kick thread) │      ✗        │      O catch   │      ✗        │      ·           │
WD-02 (boot time gap)      │      ✗        │      O fix     │      ✗        │      ✗           │
WD-03 (RT resistor drift)  │      ✗        │      O fix     │      ✗        │      ✗           │
WD-04 (CPU spike)          │      ✗        │      O fix     │      ✗        │      ✗           │
WD-05 (wrong wiring)       │      ·        │      O fix     │      ✗        │      ✗           │
───────────────────────────┼────────────────┼───────────────┼───────────────┼──────────────────┤
ES-01 (contact welding)    │      ✗        │      ✗        │      O fix     │      ✗           │
ES-02 (coil fails open)    │      ✗        │      ✗        │      O catch   │      ✗           │
ES-03 (forgot RESET)       │      ✗        │      ✗        │      O fix     │      ✗           │
ES-04 (NC contact fails)   │      ✗        │      ✗        │      O fix     │      ✗           │
ES-05 (bypass interlock)   │      ✗        │      ✗        │      O fix     │      ✗           │
───────────────────────────┼────────────────┼───────────────┼───────────────┼──────────────────┤
CAN-01 (bus load / delay)  │      ✗        │      ✗        │      ✗        │      O fix       │
CAN-02 (bus-off / frame    │      ✗        │      ✗        │      O catch   │      O fix       │
        loss)              │               │               │  (HW path)    │                   │
CAN-03 (priority inversion)│      ✗        │      ✗        │      ✗        │      O catch     │
CAN-04 (motor ctrl local   │      ✗        │      ✗        │      O catch   │      ✗           │
        mode)              │               │               │  (HW relay)   │                   │
└────────────────────────────────────────────────────────────────────────────────────────────────┘

Legend:
  O catch — this layer is the primary mechanism that detects / stops this failure
  O fix   — a design change to this layer is the primary mitigation
  ·       — partial or backup contribution
  ✗       — does not interact with this failure
```

### Gaps visible in the diagram

1. **AEB-01, AEB-02, AEB-03:** All three false-positive modes are caught only by AEB-layer fixes (sensor filtering + threshold logic). No other layer catches them — if AEB triggers falsely, the cart stops and no other layer resumes it. This is operationally annoying but safety-safe.

2. **WD-02 (boot gap):** Only the watchdog layer is involved. Neither AEB nor E-Stop can fill this gap during boot — the hardware safety relay must be held energized through the boot sequence by an explicit U-Boot kick routine.

3. **CAN-02:** This is the most dangerous gap — CAN-based stop commands cannot reach a bus-off motor controller. **Mitigation is complete only if the hardware E-Stop relay physically cuts motor controller supply, independent of CAN.** This is already the design intent per `07-safety-stack.md` §3; this failure mode confirms why that hardware path is non-negotiable.

---

## 3. Defense-in-Depth ASCII Diagram

```
        PHYSICAL WORLD (obstacle, emergency, operator)
                │
   ┌────────────▼────────────┐
   │  LAYER 1: Physical      │  Mushroom E-Stop button
   │  E-Stop (Pilz PNOZ s3)  │  → NC series loop → 24V coil
   │                         │  → K1/K2 open → motor contactor off
   │  Catches: ES-01..05     │  Fully independent of all software/firmware
   │  Failure modes: contact │  EDM feedback detects welded contacts
   │  welding, coil fail     │
   └───────────┬─────────────┘
               │ (AND — all layers must be healthy to run)
   ┌───────────▼─────────────┐
   │  LAYER 2: FPGA AEB FSM  │  Sensor decoder → AEB FSM (PL fabric)
   │  (Verilog, Kria KV260)  │  → aeb_stop GPIO → brake relay
   │                         │  Latency: 10 ns (1 PL clock @ 100 MHz)
   │  Catches: AEB-04        │  Sensor timeout → S_FAULT (fail-safe)
   │  Failure modes: false   │  Speed-adaptive thresholds via PS AXI
   │  positives, stale thrsh │
   └───────────┬─────────────┘
               │
   ┌───────────▼─────────────┐
   │  LAYER 3: TPS3813 WDT   │  GPIO kick pulse every 50 ms
   │  Hardware watchdog IC   │  RESET → MOSFET → contactor coil
   │                         │  Timeout: 100 ms (RT = 6.8 kΩ)
   │  Catches: WD-01..04     │  Independent of Zynq PS health
   │  Failure modes: boot    │  U-Boot kick during Linux boot sequence
   │  gap, zombie thread     │
   └───────────┬─────────────┘
               │
   ┌───────────▼─────────────┐
   │  LAYER 4: CAN Heartbeat │  Node IDs 0x700+N at 100 ms cycle
   │  Monitor (ROS2 node)    │  3 consecutive misses → safe state
   │                         │  Priority: safety frames ID < 0x010
   │  Catches: CAN-01..03    │  Bus-off detection → HW E-Stop GPIO
   │  Failure modes: bus     │  (CAN layer is software — lowest trust)
   │  load, bus-off, stale   │
   └─────────────────────────┘

        MOTOR CONTACTOR (24 VDC coil)
        Opens if ANY of:
          • E-Stop button pressed (NC loop opens)
          • PNOZ s3 K1/K2 de-energize (welded contact detected)
          • TPS3813 RESET asserts (kick thread died)
          • FPGA aeb_stop → brake relay (stops motor command)
          • CAN bus-off → triggers E-Stop GPIO (via ROS2 node)
```

---

## 4. Specific Design Answers

### 4.1 Boot-Time Watchdog Kick (U-Boot / Bare-Metal)

**Problem:** TPS3813 timeout is 100 ms. Linux boot takes 2–8 s on Kria KV260 with ROS2.

**Three-stage handoff:**

```
Stage 1: U-Boot (bare metal, before kernel)
  → Add to board U-Boot script (kv260_boot.scr):
    setenv wdi_kick 'mw.l 0xFF0A0048 0x1 1; sleep 0; mw.l 0xFF0A0048 0x0 1'
    # (replace 0xFF0A0048 with PS GPIO base + offset for your WDI_LINE)
    # Kick every 50 ms through 'load' and 'bootm' commands

Stage 2: Linux kernel
  → Build watchdog driver as built-in (CONFIG_XILINX_WATCHDOG=y)
  → Set kernel cmdline: systemd.unit=watchdog-kick-early.service
  → Or: add a small .ko that kicks a secondary GPIO at 50 ms intervals
    before userspace starts (early_initcall level)

Stage 3: ROS2 / userspace
  → systemd unit for the safety node:
    [Service]
    WatchdogSec=80ms
    NotifyAccess=main
  → Node calls sd_notify(0, "WATCHDOG=1") in the 50 ms kick loop
  → systemd sends SIGKILL if no WATCHDOG notify within 80 ms

Transition: Stage 1 → 2 is the critical gap.
  Set TPS3813 RT resistor for a boot timeout during commissioning:
    For 10 s boot: RT = 10000 / 13.8 ≈ 724 kΩ → use 680 kΩ
    After boot sequence validated: swap to 6.8 kΩ for 100 ms runtime timeout
  Alternatively: use a jumper to select RT for BOOT vs RUNTIME.
```

### 4.2 Contact Welding Detection (EDM Wiring)

**How force-guided contacts + EDM works:**

```
Power contactor (Curtis 1234 or Albright SW80):
  Main contacts (NO): 48 V bus → motor controller supply
  Aux NC contact: physically coupled to main contacts via spring bridge

Wiring:
  24V (+) ──→ [AUX NC of K1] ──→ [AUX NC of K2] ──→ PNOZ s3 Y1 terminal
  PNOZ s3 Y2 ──→ 0V (-)

  K1, K2 = the two output relays of PNOZ s3

Normal (healthy): main contacts open → aux NC closed → EDM loop = 24 V at Y1 → relay allows restart
Welded: main contacts stuck closed → aux NC cannot close (force-guided) → EDM loop = 0 V at Y1 → relay refuses restart

At every restart sequence:
  1. Operator presses RESET (momentary NO pulse to PNOZ s3 S1)
  2. PNOZ s3 reads EDM loop — if open, refuse (flash fault LED, don't energize)
  3. If closed, energize K1 and K2
  4. After energizing, PNOZ s3 monitors EDM — if NC aux opens unexpectedly, halt
```

### 4.3 CAN Bus-Off Recovery Procedure

**On SocketCAN (Linux, Kria KV260):**

```bash
# Disable auto bus-off recovery (critical for safety use):
ip link set can0 type can restart-ms 0

# Monitor for bus-off state:
ip -details link show can0  # check "BUS-OFF" flag in state field

# In the ROS2 safety node:
# Parse /sys/class/net/can0/statistics/bus_error or use netlink notifications
# On bus-off detection → immediately assert E-Stop GPIO → log fault
```

**Bus-off prevention:**
- Verify 120 Ω termination at both ends of bus (measure: short-circuit CANH/CANL with power off → resistance should be ~60 Ω).
- Keep bus cable length < 2 m at 500 kbit/s (at 1 Mbit/s, max is ~40 m).
- Do not connect unpowered nodes (node with VCC off sinks dominant current → stuffing errors → bus-off).

### 4.4 Double-Channel E-Stop Circuit Design

Per ISO 13849-1 Category 3 / PLd (achieved by PNOZ s3):

```
Channel 1:  24V (+) ──→ [E-Stop A NC] ──→ PNOZ S1 input A1
Channel 2:  24V (+) ──→ [E-Stop B NC] ──→ PNOZ S1 input A2
                                          (cross-monitoring in PNOZ s3)

Both channels must agree (both see 24V = button released) for relay to stay energized.
If either channel drops → relay de-energizes → K1/K2 open → motor off.
If Channel 1 shorts to 24V (bypassed) → PNOZ detects disagreement when button pressed → fault.

For dual buttons (front + rear):
  Channel 1: 24V → [Front E-Stop NC] → [Rear E-Stop NC] → A1
  Channel 2: 24V → [Front E-Stop NC mirrored] → [Rear E-Stop NC mirrored] → A2

Each button must have 2 NC contact blocks (independent mechanical actuation).
```

---

## 5. Priority Fix List (Ordered by Risk)

| Priority | ID | Action | Effort |
|----------|----|--------|--------|
| P0 | WD-02 | Implement U-Boot watchdog kick script. Without this, cart will boot-loop in any real operation. | Medium |
| P0 | CAN-02 | Confirm hardware E-Stop relay physically cuts motor controller supply, independent of CAN. Document and test. | Low (verify existing wiring) |
| P0 | ES-01 | Verify PNOZ s3 has EDM wired to motor contactor NC aux contacts. Test with forced contact weld simulation (hold contactor closed, trigger E-Stop, confirm relay refuses restart). | Medium |
| P1 | WD-01 | Move watchdog kick to RT thread (`SCHED_FIFO` priority 90, isolated CPU core) with thread death monitor. | Medium |
| P1 | AEB-01 | Add temporal filter (3-scan persistence) to AEB FSM or sensor decoder. This prevents the most common competition false-stop. | Low |
| P1 | AEB-02 | Add reflectivity threshold to LiDAR decoder; discard returns below 10% peak intensity. | Low |
| P2 | AEB-06 | Encode worst-case threshold as FPGA default; PS can only loosen, not tighten below physics minimum. Requires FPGA bitstream change. | Low |
| P2 | CAN-01 | Reserve CAN IDs 0x001–0x010 for safety frames; move telemetry to > 0x400. | Low |
| P2 | WD-03 | Replace RT resistor with 0.1% / < 25 ppm/°C part. | Low |
| P3 | AEB-05 | Add PL-side 2-condition auto-release for stuck aeb_clear. | Medium |
| P3 | WD-04 | Add PREEMPT_RT kernel + CPU isolation for kick thread. | High |
| P3 | ES-05 | Add RC monoshot on RESET line. | Low |

---

## 6. References

- TI TPS3813 Datasheet: https://www.ti.com/lit/ds/symlink/tps3813.pdf
- Pilz PNOZ s3 / s-series: https://www.pilz.com/en-INT/products/safetyrelays/pnoz-s-setrange
- IEC 60947-5-1 Annex L (force-guided contacts): https://www.iec.ch/publication/4005
- ISO 13849-1:2015 (safety relay PLd): https://www.iso.org/standard/69883.html
- IEC 62061:2015 §6.7.6 (diagnostic coverage): https://www.iec.ch/publication/22780
- ISO 11898-1 (CAN error confinement and bus-off): https://www.iso.org/standard/63648.html
- SocketCAN bus-off: https://www.kernel.org/doc/html/latest/networking/can.html
- DBSCAN for LiDAR rain filtering: https://arxiv.org/pdf/2305.01336
- Ultrasonic false positive mitigation (specular reflection): https://www.sciencedirect.com/science/article/pii/S0924271622003367
- LiDAR rain/fog degradation study: https://www.mdpi.com/1424-8220/23/15/6891
- SAE J3087 AEB performance testing (Apr 2025): https://saemobilus.sae.org/standards/j3087_202504
- U-Boot WDT command: https://docs.u-boot-project.org/en/latest/usage/cmd/wdt.html
- Siemens safety contactor EDM wiring: https://support.industry.siemens.com/cs/attachments/109807687/109807687_Contactors_in_safety_applications_V12_en.pdf

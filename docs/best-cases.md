# Best Cases & Success Criteria

---

## Phase 1 — Best Case: Safety Layer Working Perfectly

**Signs you're here:**
- Cart drives in MANUAL mode with a safety driver; AEB triggers correctly when an obstacle enters the safety zone
- Hardware watchdog test: kill the ARM Linux process → cart decelerates smoothly within 100ms
- E-stop test: press mushroom button at 10 km/h → power cuts immediately, brakes hold
- CAN bus log shows priority correctly: a simulated AEB event overrides planner commands
- Zero false AEB triggers during a clean 100m manual drive
- State machine transitions INIT → MANUAL → SAFE_STOP → MANUAL work reliably

**Key number:** Sub-microsecond fault-injection response confirmed on scope

---

## Phase 2 — Best Case: Localization & Planner Working

**Signs you're here:**
- Cart follows GPS waypoints within ±0.5m cross-track error at 10 km/h
- GPS-denied mode: cart navigates 50m using SLAM + odometry, final position error < 2m
- A* path computed in < 500ms for a 100m course segment
- Pure Pursuit controller outputs smooth steering — no oscillation at 10 km/h
- Sim distillation pipeline produces 100K+ labeled scenarios; physics filter rejects < 5% of teacher labels (teacher quality is good)
- Dataset balanced: YIELD_STOP scenarios represent ≥ 15% of samples

**Key number:** 0% unsafe labels after physics filtering

---

## Phase 3 — Best Case: GolfDrex Model Quality

**Signs you're here:**
- 4-bit INT4 model matches FP32 model on yield/stop scenarios within ±3% accuracy
- Model footprint: < 500KB at 4-bit (well under 1MB target)
- On simulation replay: YIELD_STOP recall > 97%, CONTINUE precision > 95%
- Risk score calibration: predicted CRITICAL probability > 0.8 on all collision-imminent scenarios
- Training converges in < 10 epochs on distilled dataset
- Model explicitly handles `gps_valid=0`, `lidar_valid=0` flags with conservative outputs

**Key number:** < 1MB footprint; high agreement on yield and stop scenarios

---

## Phase 4 — Best Case: FPGA Integration

**Signs you're here:**
- FINN/hls4ml synthesis completes; GolfDrex core fits in BRAM without DDR reads
- End-to-end latency (sensor → decision) < 100 μs measured on scope
- AEB overrides a simulated bad GolfDrex output (AI says CONTINUE, AEB fires) — safety layer wins
- BRAM/LUT usage < 60% — headroom for future model updates
- HIL verification: 1000 logged replay scenarios match expected decisions

**Key number:** Deterministic latency < 100 μs; BRAM/LUT headroom preserved

---

## Phase 5 — Best Case: Field Trials

**Signs you're here:**
- Smooth lane tracking within ±0.3m cross-track error at 10 km/h
- Clean obstacle yields: pedestrian walks across path → cart stops 2m before, waits, proceeds
- GPS-loss fallback: GPS removed mid-run, cart continues to goal using SLAM + odometry, arrives within 1m of target
- Full 9-hole course segment completed autonomously with zero safety interventions
- Black-box log confirms AI decisions match expected behavior throughout run
- No false AEB triggers on the entire test course

**Key number:** Smooth lane tracking, clean obstacle yields, GPS-loss fallback

---

## Stretch Goals (If Everything Goes Well)

| Goal | What It Would Prove |
|------|-------------------|
| Retrain GolfDrex on real-cart logs (mixed sim+real) | Closes simulation-to-real gap; better noise robustness |
| Run at 15 km/h (full speed) for 500m continuous | Model generalizes to full speed range |
| Multi-cart coordination (2 carts, same course) | CAN bus / localization is robust enough to track external agents |
| OTA model update over WiFi to ARM PS | Deployment pipeline validated end-to-end |
| Publish the GolfDrex model + dataset as open source | Blank-slate approach validated and reproducible |

---

## Definition of "Competition Ready"

Minimum bar before entering any timed autonomous competition:
1. All 5 phases completed with their exit criteria
2. Safety driver ran ≥ 10 consecutive laps without manual intervention
3. E-stop tested and confirmed working at max speed
4. Black-box logs reviewed — no CRITICAL risk events that weren't followed by YIELD_STOP
5. GPS-denied mode tested on actual competition course layout
6. Spare MCU/Pi pre-flashed and in the cart (hardware redundancy)

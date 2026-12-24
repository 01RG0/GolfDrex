# Worst Cases & Mitigations

> Every worst case here has a mitigation path. The design principle: **hardware safety must still function when everything else fails.**

---

## 1. Hardware Availability

### Kria KV260 Not Available / Too Expensive
- **Risk:** Core PRD assumes KV260 for sub-100μs FPGA inference
- **Fallback A:** Raspberry Pi 5 + Arduino Mega. Arduino handles AEB/watchdog/E-stop. Pi runs GolfDrex as FP32 (slower ~5ms, still safe at golf cart speeds). Loses FPGA determinism but remains functionally safe.
- **Fallback B:** Jetson Orin Nano. GPU-accelerated inference, same Pi-class ARM Linux. GolfDrex runs as INT8 on GPU at ~1ms.
- **Fallback C:** Raspberry Pi 4 only (no GPU). GolfDrex as FP32 ~20ms. Only safe at ≤5 km/h.
- **Minimum viable:** Arduino Mega handles ALL safety (AEB, E-stop, watchdog, CAN arbiter). Pi handles path planning + telemetry. AI is optional — cart still follows waypoints without GolfDrex.

### LiDAR Too Expensive or Unavailable
- 2D LiDAR (RPLidar A1 ~$100) is the minimum. Can fall back to pure ultrasonic array (8× HC-SR04 ~$5 total) but loses medium-range geometry. AEB threshold distances must be wider.
- Without any LiDAR: ultrasonic-only AEB at ≤2m range. Max safe speed drops to ≤5 km/h.

---

## 2. AI Model Failure

### GolfDrex Outputs Garbage / Never Converges
- **Detection:** Black-box log comparison — if AI outputs diverge from replay-simulation ground truth by >20%, model is not deployable
- **Fallback:** Deterministic Pure Pursuit + fixed speed rules (no AI). Cart still navigates; just without adaptive obstacle avoidance
- **Root cause:** Distillation dataset too small or unbalanced; training QAT diverged; FINN synthesis incorrect. Use floating-point fallback on ARM until fixed.

### 4-bit Quantization Degrades Decision Quality
- Aggressive INT4 may cause the model to conflate SLOW_DOWN and YIELD_STOP
- **Mitigation:** Use INT8 weights during development; switch to INT4 only when HIL tests confirm acceptable degradation on yield/stop scenarios
- **Test:** Confusion matrix on sim replay — if YIELD_STOP recall < 95%, reject INT4

### Teacher LLM Labels Wrong Safety Decisions
- LLM teacher may label "CONTINUE" in genuinely dangerous scenarios
- **Mitigation:** Physics filter — every label is post-processed; if physics says stopping distance exceeds gap, label is overridden to YIELD_STOP regardless of teacher output. This is the safety shield.

---

## 3. Sensor Failures

### GPS Signal Lost (non-competition)
- **Normal ops:** GPS loss triggers switch to dead-reckoning + LiDAR SLAM
- **Drift risk:** Without GPS correction, IMU + encoder drift accumulates (~1% of distance traveled). At 15 km/h over 100m = ~1m drift in position.
- **Mitigation:** Health flag `gps_valid=0` triggers speed_cap=5 km/h in GolfDrex; wider safety margins
- **Total GPS loss >30s:** Transition to SAFE_STOP, hold position, await recovery

### LiDAR Failure Mid-Run
- **Impact:** No sector distances → AEB loses mid-range obstacle data
- **Mitigation:** `lidar_valid=0` → GolfDrex outputs conservative speed cap. AEB falls back to ultrasonic only. Speed drops to ≤5 km/h.
- **If ultrasonic also fails:** Immediate SAFE_STOP

### IMU Drift / Failure
- **Impact:** Dead reckoning unreliable
- **Mitigation:** Wheel encoder odometry alone with zero yaw correction. Only valid for straight-line or gentle curves. Trigger SAFE_STOP after >10s of IMU-invalid.

### Camera Obstruction (mud, sun glare)
- **Low impact:** Camera outputs are not in the safety path. `camera_valid=0` → AI gets zeros for obstacle_class/distance. AI falls back to LiDAR data.

---

## 4. Software / Firmware Failures

### ARM Linux OS Crash / Freeze
- **Impact:** Path planner, GolfDrex inference, telemetry all stop
- **Mitigation:** Hardware watchdog detects loss of heartbeat in <100ms → FPGA cuts throttle, applies brakes. Cart decelerates safely. Physical E-stop relay still functional.

### CAN Bus Communication Error
- **Impact:** ECU stops receiving valid commands
- **Mitigation:** ECU should be programmed to safe-stop on CAN timeout (most golf cart ECUs do this natively). CAN arbiter validates CRCs — invalid frames are dropped, not forwarded.

### FPGA Bitstream Corruption / Partial Reconfiguration Failure
- **Impact:** PL side may lose AEB or CAN logic
- **Mitigation:** Hardware E-stop relay is wired directly to motor contactor — independent of FPGA. Physical mushroom button always works.

---

## 5. Physical / Mechanical

### Brake Failure
- **Impact:** Stopping distance exceeds model assumptions
- **Mitigation:** Pre-run brake test (drive at 10 km/h, full stop, measure distance). Calibrate AEB threshold to 2× measured stopping distance. If brakes feel soft → abort run.
- **Minimum safe stopping distance at 15 km/h:** ~3–5m (depends on brake system)

### Wheel Encoder Slip / Skip
- **Impact:** Odometry incorrect
- **Mitigation:** Cross-check encoder speed against IMU-integrated speed. If discrepancy >10%, flag encoder as suspect, switch to IMU-only odometry.

### Cart Runs Off Course / Edge Case Map Miss
- **Impact:** Path planner outputs cross_track_error outside training distribution
- **Mitigation:** Saturate cross_track_error input to GolfDrex at ±3m. Train on out-of-distribution states to output YIELD_STOP. Add physical boundary markers (cones) as redundant stop triggers.

---

## 6. Training / Deployment

### Simulation-to-Real Gap
- **Risk:** GolfDrex trained in sim performs poorly on real cart due to sensor noise differences
- **Mitigation:** Add synthetic noise to sim sensor data (Gaussian + outlier spikes). Log real cart data in MANUAL mode → retrain on mixed sim+real dataset after Phase 1.

### FINN Synthesis Fails (Resource Overflow)
- **Risk:** 4-bit MLP exceeds available BRAMs/LUTs on target FPGA
- **Mitigation:** If KV260 is not available or model is too large, run GolfDrex as INT8 TFLite/ONNX Runtime on ARM. Latency ~5ms is still safe at golf cart speeds.
- **Target architecture:** Start with the smallest model that meets sim accuracy (try 3 layers × 128 units = ~100K params) before scaling up.

---

## Failure Priority Matrix

| Failure | Probability | Impact | Has Hardware Fallback? |
|---------|------------|--------|----------------------|
| GPS loss | High | Medium | Yes — SLAM/odometry |
| AI model misbehaves | Medium | Medium | Yes — deterministic Pure Pursuit |
| OS crash | Medium | High | Yes — hardware watchdog |
| LiDAR failure | Low | High | Partially — ultrasonic only |
| Brake failure | Low | Critical | Partial — E-stop cuts power |
| FPGA bitstream bad | Very Low | High | Yes — physical E-stop |
| Total sensor blackout | Very Low | Critical | E-stop only |

# Phased Roadmap

> Build order is strict: each phase's safety criterion must pass before the next phase is started. Never test AI before the safety layer is verified.

---

## Phase 1 — Safety & Vehicle Code

**Goal:** The cart can be driven manually with all safety overrides active and verified.

### Deliverables
- [ ] FPGA/MCU: Parallel sensor I/O with hardware timestamps
- [ ] FPGA/MCU: AEB fixed-logic state machine (ultrasonic + LiDAR zones)
- [ ] FPGA/MCU: Hardware watchdog (100ms heartbeat timeout → throttle cut)
- [ ] FPGA/MCU: CAN bus driver + command arbiter (priority: E-Stop > AEB > AI > Planner)
- [ ] ARM/Pi: Sensor drivers + health monitor (LiDAR, ultrasonic, IMU, GPS, encoders)
- [ ] ARM/Pi: Vehicle state machine (INIT, MANUAL, AUTO, SAFE_STOP, FAULT)
- [ ] ARM/Pi: PID actuation (steering, throttle, braking with rate limiters)
- [ ] Hardware: Physical E-stop mushroom button wired to motor contactor relay (NC circuit)
- [ ] Hardware: Manual override priority (driver pedal/wheel disconnects AI immediately)
- [ ] Integration: Black-box data logger running on ARM PS

### Exit Criteria
- [ ] Sub-microsecond AEB trigger confirmed on oscilloscope
- [ ] Watchdog test: kill ARM process → cart stops within 100ms
- [ ] E-stop test: press button at 10 km/h → cart stops safely
- [ ] Zero false AEB triggers during 100m manual drive at 10 km/h
- [ ] State machine all transitions verified (inject faults)

### Hardware Needed for Phase 1
- CAN transceiver (SN65HVD230 or MCP2551) + termination resistors
- Ultrasonic sensors (≥4 × HC-SR04 or TFMini) for AEB zones
- Safety relay module (Schmersal, Pilz PNOZ, or equivalent)
- Mushroom E-stop button (NC contact)
- LiDAR (RPLidar A1 minimum; Velodyne Puck 16 if budget allows)
- IMU (MPU-9250 or BNO055)
- Wheel encoders (quadrature, ≥256 CPR)

---

## Phase 2 — Localization & Sim Distillation

**Goal:** Cart follows GPS waypoints autonomously. Simulation pipeline produces labeled training dataset.

### Deliverables
- [ ] GPS integration + NMEA parsing (u-blox M8/M9 recommended)
- [ ] Localization: EKF fusing GPS + IMU + wheel encoders
- [ ] Localization (GPS-denied): LiDAR SLAM / AMCL against pre-built map
- [ ] Map building: Drive course manually, build 2D occupancy grid with Cartographer or gmapping
- [ ] Path planner: A* / Dijkstra on occupancy grid, waypoint list input
- [ ] Path controller: Pure Pursuit → cross_track_error, heading_error, distance_to_goal
- [ ] Simulation environment: Python/Webots/CARLA sim generating golf cart scenarios
- [ ] Teacher labeling: Offline LLM/Drex annotates state vectors with probability distributions
- [ ] Physics filter: Reject any label that violates stopping distance / collision physics
- [ ] Dataset export: (state_vector, soft_probs) pairs in HDF5 or Parquet

### Exit Criteria
- [ ] GPS waypoint following within ±0.5m cross-track error at 10 km/h
- [ ] GPS-denied: SLAM localization error < 2m over 100m run
- [ ] Dataset: ≥ 50K labeled scenarios; < 5% rejected by physics filter
- [ ] Dataset: YIELD_STOP ≥ 15% of samples; CRITICAL risk ≥ 5%

---

## Phase 3 — GolfDrex 4-bit QAT

**Goal:** Compact 4-bit student model trained from scratch, verified on simulation replay.

### Deliverables
- [ ] Architecture selection: MLP or 1D-CNN, ≤ 500K params
- [ ] Brevitas (PyTorch) or QKeras (TF) QAT setup with INT4/APoT quantization
- [ ] Training on distilled dataset (soft KL-divergence loss + hard safety loss)
- [ ] Model evaluation: accuracy, calibration, confusion matrix on held-out sim scenarios
- [ ] ONNX export and FINN/hls4ml synthesis attempt
- [ ] FP32 fallback build (ONNX Runtime on ARM) as backup

### Exit Criteria
- [ ] Model footprint: < 1 MB at 4-bit
- [ ] YIELD_STOP recall: > 95% on sim test set
- [ ] CONTINUE precision: > 93% (minimize false positives that cause unnecessary stops)
- [ ] 4-bit vs FP32 degradation: < 5% on yield/stop scenarios
- [ ] FINN synthesis fits on target FPGA (or ARM FP32 fallback confirmed ≤ 20ms)

---

## Phase 4 — FPGA Integration

**Goal:** GolfDrex core running on FPGA alongside safety logic.

### Deliverables
- [ ] FINN bitstream for GolfDrex 4-bit core on KV260 (or hls4ml alternative)
- [ ] AXI interface from PS state vector assembly to PL GolfDrex core
- [ ] End-to-end latency measurement (sensor → decision → CAN frame)
- [ ] HIL verification: replay 1000+ logged scenarios, compare FPGA output vs expected
- [ ] AEB override test: FPGA AEB fires correctly when GolfDrex outputs CONTINUE in collision scenario
- [ ] Resource utilization report: BRAM/LUT/DSP usage

### Exit Criteria
- [ ] Deterministic latency < 100 μs (sensor-to-decision on FPGA)
- [ ] BRAM/LUT usage < 70% (headroom for safety logic)
- [ ] AEB overrides AI on 100% of injected collision scenarios
- [ ] No timing violations in Vivado implementation

---

## Phase 5 — Field Trials

**Goal:** Closed-course autonomous operation with safety driver.

### Deliverables
- [ ] Course mapped and uploaded to ARM PS
- [ ] Full autonomous lap at 10 km/h with safety driver
- [ ] GPS-denied lap test (remove GPS module mid-run)
- [ ] Pedestrian obstacle yield test (walk into cart's path)
- [ ] Black-box log review after each test session
- [ ] Model fine-tuning loop: collect real cart data → retrain → redeploy

### Exit Criteria
- [ ] ≥ 10 consecutive laps without manual safety intervention
- [ ] Clean pedestrian yields in ≥ 5/5 trials
- [ ] GPS-denied mode: arrives within 2m of goal after 200m run
- [ ] E-stop tested at full speed before every session
- [ ] No CRITICAL risk events without corresponding YIELD_STOP action

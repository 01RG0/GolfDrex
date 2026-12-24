# GolfDrex — Project Walkthrough

> **Hardware Note:** Target is AMD Kria KV260 per PRD, but actual hardware may be simpler (Raspberry Pi 4/5, Jetson Nano, smaller Zynq, Arduino-class MCU for safety-only). Architecture is designed to degrade gracefully — the AI decision layer is the last thing to need the KV260; the safety stack and CAN arbiter can run on much simpler hardware.

---

## What Are We Building?

A battery-powered golf cart that drives itself autonomously on a known course. No cloud, no internet, no GPU. Everything runs onboard in real time.

The core idea: separate **safety-critical deterministic logic** (never fails, runs on hardware) from **AI decision-making** (can be wrong, always overridable).

```
Sensors → [FPGA Safety Layer] → [AI: GolfDrex] → [CAN Arbiter] → ECU → Motors
                 ↑ can veto any AI command ↑
```

---

## The Three Layers

### Layer 1 — Hardware Safety (Cannot Be Bypassed)
- **What:** AEB state machine, hardware watchdog, E-stop relay, wheel encoder reads
- **Where:** FPGA fabric (PL side) or dedicated MCU
- **Timing:** Sub-microsecond response
- **Fails safe:** If this layer dies → everything stops

### Layer 2 — Deterministic Software (No AI)
- **What:** Sensor parsing, map/GPS localization, A* path planning, PID actuation, CAN packing, state machine (INIT/MANUAL/AUTO/SAFE_STOP/FAULT)
- **Where:** ARM Linux (PS side) or Raspberry Pi
- **Language:** C++, Python, ROS2
- **Fails safe:** Falls back to SAFE_STOP if AI layer drops heartbeat

### Layer 3 — GolfDrex AI (Decision Only)
- **What:** Compact 4-bit neural network reads state vector, outputs action probabilities
- **Where:** FPGA fabric (4-bit MLP via FINN/hls4ml) or as a software fallback on ARM
- **Outputs:** `action_choice`, `risk_score`, `speed_cap`
- **Fails safe:** Layer 1 & 2 override it at all times

---

## Data Flow (One Decision Cycle)

```
1. Sensors sampled in parallel (FPGA timestamps all)
2. State vector assembled (32–128 numerical features):
   - LiDAR: 16–32 sector distances + closing speed
   - Ultrasonic: 4–8 bumper distances
   - GPS/pose: cross_track_error, heading_error, distance_to_goal
   - IMU/ECU: speed, yaw_rate, steering_angle, acceleration
   - Camera: obstacle_class, distance, lane_status (compact outputs only)
   - Health flags: GPS_valid, LiDAR_valid, camera_valid, IMU_valid
3. GolfDrex forward pass (< 100 μs target on FPGA)
4. CAN arbiter applies priority: E-Stop > AEB > GolfDrex > Planner
5. Speed/steering commands sent to ECU
6. Black-box log: (state_vector, probs, override_flag, can_cmd)
```

---

## GPS-Denied (Competition Mode)

When GPS is removed:
1. Start from known (x0, y0, yaw0) coordinates
2. Wheel encoder + IMU odometry updates pose at 50–100 Hz
3. LiDAR scan matching corrects drift against pre-built map every 100ms
4. A* planner computes route → Pure Pursuit outputs cross_track_error / heading_error
5. Those errors feed into GolfDrex just like GPS-based errors would
6. GolfDrex never sees "GPS is gone" — it just gets updated pose errors from a different source

---

## Training Pipeline (GolfDrex)

```
Simulator → Scenarios → Teacher LLM labels probabilities
                      → Physics filter rejects unsafe labels
                      → Dataset: (state_vector, soft_probs)
                      → 4-bit QAT training (Brevitas/QKeras)
                      → ONNX export → FINN/hls4ml synthesis → FPGA bitstream
```

Teacher labeling is done **offline** — the LLM never runs on the cart.

---

## Phased Build Order

| Phase | What You Need Working First | When You Can Test |
|-------|----------------------------|-------------------|
| 1 | FPGA safety layer, CAN arbiter, PID, E-stop | Day 1 — drive manually with safety overrides active |
| 2 | Localization (GPS + odometry), A* planner, simulator | Before any AI — cart follows waypoints deterministically |
| 3 | GolfDrex trained on sim data | Bench-test only — replay logs, verify outputs |
| 4 | GolfDrex on FPGA | Closed-track low-speed test with safety driver |
| 5 | Full field trials | Competition-ready |

**Key rule: never test Phase N until Phase N-1 safety criteria are confirmed.**

---

## Hardware Fallback Ladder

If KV260 is not available or too expensive, use this fallback ladder:

| Tier | Hardware | Capability Lost |
|------|----------|----------------|
| Full | Kria KV260 | Nothing — full PRD |
| Good | Jetson Orin Nano | GolfDrex runs as INT8 on GPU, not FPGA; still fast |
| Minimal | Raspberry Pi 5 + Arduino Mega | GolfDrex as FP32 Python on Pi; Arduino handles AEB/watchdog |
| Bare | Arduino Mega only | Safety layer only; no AI; pure waypoint following |

The safety layer (AEB, watchdog, E-stop) should be on a **separate microcontroller** regardless of which tier is chosen, so the main compute can crash without killing safety.

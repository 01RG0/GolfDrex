# System Architecture

> Hardware may be simpler than Kria KV260. All layers are designed so the safety stack can run on a cheap MCU (Arduino/STM32) while the AI layer is optional and always overridable.

---

## Block Diagram

```
┌─────────────────────────────────────────────────────────────────┐
│                        SENSOR INPUTS                            │
│  LiDAR │ Ultrasonic │ GPS/RTK │ IMU │ Wheel Encoders │ Camera  │
└───────────────────────┬─────────────────────────────────────────┘
                        │ hardware timestamps
                        ▼
┌─────────────────────────────────────────────────────────────────┐
│              LAYER 1 — FPGA/MCU SAFETY FABRIC                  │
│  ┌──────────────┐  ┌─────────────┐  ┌──────────────────────┐  │
│  │ AEB State    │  │  Hardware   │  │  Wheel Encoder /     │  │
│  │ Machine      │  │  Watchdog   │  │  IMU Dead Reckoning  │  │
│  │ (< 1 μs)    │  │  (100ms)    │  │  (encoder pulses)    │  │
│  └──────┬───────┘  └──────┬──────┘  └──────────────────────┘  │
│         │  VETO           │  VETO                              │
└─────────┼─────────────────┼──────────────────────────────────-─┘
          │                 │
          ▼                 ▼
┌─────────────────────────────────────────────────────────────────┐
│              LAYER 2 — DETERMINISTIC SOFTWARE (ARM/Pi)         │
│  ┌────────────┐  ┌──────────────┐  ┌──────────────────────┐  │
│  │ Sensor     │  │ Localization │  │ A* Path Planner      │  │
│  │ Drivers &  │  │ GPS/SLAM     │  │ → cross_track_error  │  │
│  │ Health Mon │  │ /Odometry    │  │   heading_error      │  │
│  └──────┬─────┘  └──────┬───────┘  └──────────┬───────────┘  │
│         └───────────────┴────────────┐         │              │
│                                      ▼         ▼              │
│                              ┌──────────────────────┐         │
│                              │  State Vector Builder │         │
│                              │  (32–128 features)   │         │
│                              └──────────┬───────────┘         │
└─────────────────────────────────────────┼─────────────────────┘
                                          │
                                          ▼
┌─────────────────────────────────────────────────────────────────┐
│              LAYER 3 — GolfDrex AI (FPGA 4-bit or SW)         │
│                                                                 │
│    state_vector (32–128 floats)                                │
│         ↓                                                       │
│    [4-bit MLP / 1D-CNN / TCN] (50K–500K params, < 1 MB)       │
│         ↓                                                       │
│    action_choice: CONTINUE / SLOW_DOWN / YIELD_STOP /         │
│                   STEER_LEFT / STEER_RIGHT (softmax)           │
│    risk_score:    LOW / MEDIUM / HIGH / CRITICAL (sigmoid)    │
│    speed_cap:     0 / 5 / 10 / 15 km/h (discrete)            │
└──────────────────────────┬──────────────────────────────────────┘
                           │
                           ▼
┌─────────────────────────────────────────────────────────────────┐
│              CAN COMMAND ARBITER                                │
│                                                                 │
│  Priority (highest wins):                                       │
│    1. Physical E-Stop relay (direct motor contactor)           │
│    2. Fixed-Logic AEB (FPGA, independent of OS)               │
│    3. GolfDrex AI output                                        │
│    4. Mission Planner (GPS waypoint following)                  │
│                                                                 │
│  → Packs CAN frames → CRC check → ECU                          │
└──────────────────────────┬──────────────────────────────────────┘
                           │
                           ▼
                    ┌────────────┐
                    │  Golf Cart │
                    │  ECU/Motor │
                    │  Controller│
                    └────────────┘
```

---

## State Machine

```
INIT ──(hw ok, manual)──► MANUAL
MANUAL ──(arm command)──► AUTO
AUTO ──(obstacle/fault)──► SAFE_STOP
AUTO ──(critical fault)──► FAULT
SAFE_STOP ──(cleared)──► MANUAL
FAULT ──(power cycle)──► INIT
```

- **INIT:** Sensor self-test, CAN bringup, map load
- **MANUAL:** Driver in control; safety overrides still active
- **AUTO:** GolfDrex + planner in control
- **SAFE_STOP:** Controlled deceleration to standstill, hold position
- **FAULT:** Immediate stop, log dump, alert

---

## Compute Allocation

| Component | Where It Runs | Timing |
|-----------|---------------|--------|
| AEB state machine | FPGA PL / Arduino | < 1 μs |
| Hardware watchdog | FPGA PL / dedicated WD IC | 100 ms timeout |
| Sensor I/O + timestamping | FPGA PL | < 1 μs |
| Wheel encoder pulses | FPGA PL | hardware |
| Sensor parsing + health | ARM PS / Raspberry Pi | 10 ms |
| Localization (GPS/SLAM) | ARM PS / Raspberry Pi | 100 ms |
| A* path planner | ARM PS / Raspberry Pi | 500 ms (pre-computed) |
| Pure Pursuit controller | ARM PS / Raspberry Pi | 10 ms |
| State vector assembly | ARM PS / Raspberry Pi | 1 ms |
| GolfDrex inference | FPGA PL (4-bit) or ARM (FP32) | < 100 μs (FPGA) / ~5 ms (ARM) |
| CAN arbiter + packing | FPGA PL | < 10 μs |
| Black-box telemetry | ARM PS / Raspberry Pi | async, 10–100 Hz |

---

## Interface Contracts

### State Vector Schema (input to GolfDrex)
```python
{
  # LiDAR (16–32 sectors)
  "lidar_sectors": [float] * 32,     # meters, nearest obstacle per sector
  "lidar_closing_speed": [float] * 32, # m/s, positive = approaching

  # Ultrasonic (bumpers)
  "ultrasonic": [float] * 8,          # meters, 0.0 if not installed

  # Pose / route
  "cross_track_error": float,          # meters, signed (left/right of path)
  "heading_error": float,              # radians
  "distance_to_goal": float,           # meters
  "speed_zone": int,                   # 0=stop, 1=slow(5), 2=normal(10), 3=fast(15)

  # Ego motion
  "current_speed": float,              # km/h
  "steering_angle": float,             # degrees
  "yaw_rate": float,                   # deg/s
  "acceleration": float,               # m/s²

  # Camera (optional, zeros if no camera)
  "obstacle_class": int,               # 0=none, 1=pedestrian, 2=vehicle, 3=static
  "obstacle_distance": float,          # meters
  "lane_valid": int,                   # 0/1

  # Health flags
  "gps_valid": int,                    # 0/1
  "lidar_valid": int,                  # 0/1
  "camera_valid": int,                 # 0/1
  "imu_valid": int                     # 0/1
}
```

### GolfDrex Outputs
```python
{
  "action_choice": [float] * 5,  # softmax: CONTINUE, SLOW_DOWN, YIELD_STOP, STEER_LEFT, STEER_RIGHT
  "risk_score": [float] * 4,     # ordinal: LOW, MEDIUM, HIGH, CRITICAL
  "speed_cap": int               # 0, 5, 10, or 15 km/h
}
```

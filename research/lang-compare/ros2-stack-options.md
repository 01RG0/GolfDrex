# ROS2 Software Stack Options — GolfDrex KV260

**Platform:** AMD Kria KV260 · ARM Cortex-A53 @ 1.333 GHz (4-core) · ROS2 Humble · Ubuntu 22.04  
**Date:** 2026-12-24

---

## Topic 1 — ROS2 Node Language: rclpy vs rclcpp

### Measured baselines (from benchmarks)

| Metric | rclcpp (C++) | rclpy (Python) |
|---|---|---|
| Callback latency | < 50 µs | 0.5 – 3 ms |
| Large-data throughput | Baseline | 30×–100× slower |
| GIL contention | None | Present; blocks concurrent callbacks |
| Memory per node | ~8–15 MB | ~25–50 MB (Python runtime) |
| Debug / iterate speed | Slower (compile cycle) | Fast |
| rclcpp/rclpy overhead source | rcl C layer, zero-copy eligible | C→Python object conversion on every message |

The 30×–100× throughput gap applies to large payloads (images, point clouds). For small messages (a 64-float vector, a CAN frame, a heartbeat) the gap is narrower — roughly 5×–10× — but latency jitter under the GIL is still a risk when several sensor callbacks fire at the same time.

---

### Per-node recommendation

| Node | Frequency | Verdict | Reason |
|---|---|---|---|
| **State vector assembly** | 20 Hz (50 ms window) | **C++ (rclcpp)** | Subscribes to 5+ sensor topics simultaneously; GIL jitter can delay assembly into the next cycle. At 20 Hz there is 50 ms per tick — Python latency is technically inside that budget, but simultaneous callbacks will stack under the GIL and add ~1–6 ms of unpredictable delay per 10-sensor burst. Use `rclcpp::WallTimer` + a single `spin_some` thread. |
| **GolfDrex inference bridge** | 20 Hz | **C++ (rclcpp)** | PS→PL DMA and PL→PS result involve memory-mapped I/O and tight timing. Python `ctypes`/`mmap` adds ~1–2 ms per round-trip. Keep the DMA calls and the ROS2 publisher in the same C++ thread. |
| **Safety supervisor** | 10 Hz (watchdog tick) + event | **C++ (rclcpp)** | State machine must respond to missed heartbeats in < 100 ms. Python is acceptable here in pure timing terms, but C++ is safer under load because the safety node must preempt even when the A53 is saturated by AMCL resampling. |
| **CAN bridge** | Event-driven | **Use ros2_socketcan as-is (C++)** | The existing `ros2_socketcan` package is C++ and handles all framing. Write a thin Python launch file on top if you need remapping, nothing more. |
| **EKF / AMCL** | — | **Do not rewrite** | nav2_amcl and robot_localization are already C++. Leave them alone. |

**Bottom line:** Write state vector assembly, inference bridge, and safety supervisor in C++. The whole custom-code surface is ~600–900 lines of C++; that is not a burden worth avoiding with Python.

---

## Topic 2 — Nav2 vs Alternatives

### Options compared

| Option | Complexity | RAM (approx) | Fits KV260? | Notes |
|---|---|---|---|---|
| **Full Nav2** (AMCL + BT navigator + dual costmap) | High | 400–600 MB total process set | Tight | BT navigator, costmap2d, two nav2_lifecycle nodes add ~200 MB on top of AMCL alone. |
| **Nav2 lite** (AMCL + map_server + regulated_pure_pursuit only) | Medium | ~180–250 MB | Yes | Skip BT navigator; call the controller server directly with a simple C++ action client. This is the recommended path. |
| **Autoware Universe** | Very high | > 4 GB | No | Full self-driving stack; requires Jetson/x86. Pointless for one fairway. |
| **Custom pure pursuit only** | Low | < 50 MB | Yes | Need to roll your own localization or accept GPS drift. Pure pursuit alone gives you path-following but no localization. |
| **micro-ROS** | Low | N/A (MCU-side) | Safety MCU only | Not a navigation alternative; see Topic 3 on safety MCU use. |

### Why Nav2 lite beats a fully custom stack

A 200-line pure pursuit loop is easy to write but it does **not** include:
- AMCL (you said you want it)
- Costmap obstacle inflation (you need this for cart-path obstacles)
- Velocity smoother (the A53 runs AMCL + pure pursuit fine; smoothing prevents wheel slippage)

Nav2's `nav2_regulated_pure_pursuit_controller` does exactly what a golf cart needs: curvature-limited velocity regulation around bends. It runs under 3% of one A53 core. The only Nav2 component worth skipping is the **BehaviorTree navigator** (`nav2_bt_navigator`) — replace it with a 50-line C++ action client that sends `NavigateToPose` goals from a pre-loaded waypoint list. This saves ~40 MB and removes the BT XML complexity.

### RECOMMENDATION — Nav2 lite

```
nav2_amcl          ← localization, 500 particles
nav2_map_server    ← static fairway map (pgm + yaml)
nav2_controller_server  + regulated_pure_pursuit_controller
nav2_velocity_smoother
nav2_lifecycle_manager (controller + localization only)
```

Skip: `nav2_bt_navigator`, `nav2_planner_server` (use static waypoint list instead), `nav2_behavior_server`.

---

## Topic 3 — DDS Middleware

### Numbers

| Middleware | Latency (256B msg) | Throughput (small msgs) | RAM/process | ARM embedded fit |
|---|---|---|---|---|
| **FastDDS** (default ROS2 Humble) | ~30 µs | Baseline | 150 MB+ | Acceptable; default tuning is wasteful |
| **CycloneDDS** | ~15 µs | +40–50% vs FastDDS for small payloads | ~80–100 MB | Good; designed for low-latency intraprocess |
| **Zenoh** (rmw_zenoh) | < 10 µs claimed | High (P2P) | Low | Not production-ready for ROS2 Humble as of 2024; skip |
| **micro-XRCE-DDS** | N/A (MCU side) | N/A | Fits in tens of KB | Purpose-built for microcontrollers; pairs with any rmw on the agent side |

CycloneDDS halves message latency versus FastDDS for the sub-1KB messages that dominate this stack (sensor frames, action goals, heartbeats). The robotlens.dev Nav2 profiling article confirms the DDS layer alone accounts for 150 MB+ of RAM under FastDDS defaults. CycloneDDS's lower baseline directly reduces AMCL jitter because the particle filter's laser scan subscription fires more consistently.

Switch RMW:
```bash
export RMW_IMPLEMENTATION=rmw_cyclonedds_cpp
```
Install: `sudo apt install ros-humble-rmw-cyclonedds-cpp`

### micro-XRCE-DDS / micro-ROS for the safety MCU

**Arduino Mega (ATmega2560) is NOT supported by micro-ROS.** The ATmega2560 has only 8 KB SRAM — micro-ROS requires tens of KB minimum. The micro-ROS Arduino library officially supports:
- Arduino Portenta H7 (Cortex-M7)
- Arduino Due (Cortex-M3) ← community supported, tight fit
- Teensy 4.0 / 4.1 (Cortex-M7) ← best option

**Replace the Arduino Mega with a Teensy 4.1** for the safety MCU layer. Teensy 4.1 (Cortex-M7, 1 MB RAM) is officially supported, runs micro-ROS Humble, and can handle CAN via a MCP2515 shield or the built-in CAN controller. This lets the safety MCU publish heartbeat and emergency-stop topics directly into the ROS2 graph over USB serial, replacing the custom CAN heartbeat node on the A53.

---

## Key Questions — Direct Answers

**Q1. 20 Hz state vector assembly: Python or C++?**  
C++. Python's 0.5–3 ms latency is inside the 50 ms window but GIL contention across simultaneous sensor callbacks will add unpredictable 1–6 ms stalls. At 20 Hz on an A53 that is simultaneously running AMCL, those stalls become missed cycles. Use rclcpp.

**Q2. Is Nav2 worth it for a single-hole golf course?**  
Yes, but use Nav2 lite. If you already want AMCL (you do), you are already pulling in the heaviest Nav2 component. Adding the regulated pure pursuit controller and a static costmap costs another ~40 MB and ~5% CPU but buys obstacle inflation and velocity smoothing. Skip the BT navigator; use a 50-line waypoint action client instead.

**Q3. Does CycloneDDS meaningfully reduce AMCL jitter on the A53?**  
Yes. CycloneDDS halves the per-message DDS round-trip (~15 µs vs ~30 µs) and uses ~50 MB less RAM per process. On a 4-core A53 running AMCL + controller + state vector node simultaneously, the memory reduction alone lowers cache pressure and improves scheduling predictability. Set `RMW_IMPLEMENTATION=rmw_cyclonedds_cpp` in every node's launch file.

**Q4. Can micro-ROS on Arduino Mega replace the custom CAN heartbeat node?**  
No — the Mega has insufficient RAM. Use a **Teensy 4.1** instead. It runs micro-ROS natively, has a built-in CAN controller, and costs ~$30. This eliminates one A53-side ROS2 node entirely.

---

## Minimum Viable Software Stack — KV260 A53, 80% CPU budget

Target: 500-particle AMCL + 20 Hz inference + safety, all cores ≤ 80%.

```
RMW:        CycloneDDS  (saves ~100 MB RAM vs FastDDS default)

Custom nodes (all C++ / rclcpp):
  golfdex_state_vector    — 20 Hz, subscribes to GPS/IMU/encoder/lidar
  golfdex_inference_bridge — 20 Hz, PS↔PL DMA, publishes /action
  golfdex_safety_supervisor — 10 Hz watchdog, emergency stop state machine

Nav2 (C++, existing packages):
  nav2_amcl               — 500 particles, 10 Hz laser scan
  nav2_map_server         — static fairway map
  nav2_controller_server  — regulated_pure_pursuit_controller
  nav2_velocity_smoother
  nav2_lifecycle_manager  — manages controller + localization only

CAN / hardware:
  ros2_socketcan          — existing C++ package, no changes
  Teensy 4.1 + micro-ROS  — replaces Arduino Mega, publishes /heartbeat

Skipped intentionally:
  nav2_bt_navigator       — replaced by 50-line waypoint action client
  nav2_planner_server     — static waypoint list, no online planning
  nav2_behavior_server    — no recovery behaviors needed for straight fairway
  rclpy for any real-time node
  Zenoh / rmw_zenoh       — not production-ready on Humble
  Autoware                — hardware overkill by 10×
```

### Rough CPU budget (A53 @ 1.333 GHz, all 4 cores)

| Component | Est. CPU % (single core equiv.) |
|---|---|
| nav2_amcl (500 particles, 10 Hz) | 15–25% |
| State vector node (20 Hz, 64 features) | 3–5% |
| GolfDrex inference bridge (DMA + publish) | 5–10% |
| Safety supervisor (10 Hz) | < 1% |
| ros2_socketcan (CAN I/O) | 1–2% |
| Nav2 controller + smoother | 3–5% |
| DDS overhead (CycloneDDS) | 5–8% |
| **Total** | **~33–56%** |

This leaves 24–47% headroom, comfortably under the 80% target. The dominant cost is AMCL; if profiling shows > 30% there, reduce particle count to 300 and re-tune `alpha` parameters rather than switching architectures.

---

## Sources

- [ROS 2 Python vs C++: Which Language Should You Use?](https://robotlens.dev/learn/ros2-python-vs-cpp-language/)
- [ros2_latency benchmarks](https://github.com/karl-stiller/ros2_latency)
- [Nav2 Path Tracking Controllers: MPPI vs DWB vs Regulated Pure Pursuit](https://robotlens.dev/learn/nav2-controllers-mppi-dwb-rpp-comparison/)
- [Nav2 Performance Profiling on Low-Power Computers](https://robotlens.dev/learn/nav2-performance-profiling-low-power-computers/)
- [Fast DDS vs Cyclone DDS: ROS 2 Middleware Compared](https://inferensys.com/differences/physical-ai-and-humanoid-robotics-software/real-time-motion-planning-middleware/fast-dds-vs-cyclone-dds)
- [Performance Evaluation of ROS2-DDS middleware implementations (arXiv 2412.07485)](https://arxiv.org/html/2412.07485v1)
- [Beluga AMCL performance report](https://ekumenlabs.com/blog/posts/big-shoes-to-fill-beluga-performance-report/)
- [micro-ROS Supported Hardware](https://micro.vulcanexus.org/docs/overview/hardware/)
- [micro-ROS Arduino library](https://github.com/micro-ROS/micro_ros_arduino)
- [AMD Kria RoboticsAI](https://github.com/amd/Kria-RoboticsAI)

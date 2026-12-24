# Phase 1 — Safety & Vehicle Code

**Exit criterion:** Sub-microsecond fault-injection response; safe manual takeover; zero false stalls.

## What To Build First

The safety layer is the foundation. Nothing autonomous runs until this passes.

### 1. CAN Bus Driver (Day 1 priority)
- Identify golf cart ECU CAN message IDs for throttle, steering, brake
- Connect MCP2515 SPI CAN controller (or Zynq AXI CAN) to CAN transceiver (SN65HVD230)
- Use SocketCAN on Linux to sniff traffic in MANUAL mode
- Implement arbiter: priority queue → E-Stop > AEB > AI > Planner

### 2. Emergency Stop Relay
- Wire mushroom button (NC) → 24V safety relay coil → motor contactor
- Test: cart driving at 5 km/h, press button → verify power cuts in <100ms
- Use a Schmersal AZ 15 or Phoenix Contact PSR-SCP series relay

### 3. AEB State Machine

> **CRITICAL — revised thresholds based on real braking data (see `research/gap-04-braking-data.md`):**
> - Wet turf μ is 0.17–0.24 (NOT 0.35 as in the original analytical model)
> - A real brake-by-wire golf cart measured 5.63 m to stop from **10 km/h** (MDPI 2025)
> - Standard flyback diode suppression gives 100 ms contactor drop-out (+0.42 m travel)
> - **Minimum AEB hard-stop zone: 6 m at 15 km/h; 8 m recommended (1.5× safety margin)**

```
IF any_ultrasonic_distance < 1.5m → IMMEDIATE_STOP   (bumper zone, all speeds)
IF LiDAR_nearest_in_front < 6.0m AND speed > 10km/h → HARD_STOP
IF LiDAR_nearest_in_front < 8.0m AND speed > 10km/h → WARN + SLOW_DOWN
IF LiDAR_nearest_in_front < 3.0m AND speed ≤ 10km/h → HARD_STOP
```
- These are STARTING values — calibrate with actual brake hardware before competition
- Use Zener/TVS + diode suppression on contactor coil (not bare diode) to get drop-out from 100ms → 10–30ms

### 4. Hardware Watchdog
- ARM PS sends heartbeat pulse every 50ms
- FPGA/MCU: if no pulse in 100ms → cut throttle, engage brake
- Test: `kill -9 <ros2_node_pid>` → cart stops within 100ms

### 5. Sensor Drivers
Order of implementation:
1. IMU (MPU-9250 via SPI or I2C) — needed for dead reckoning
2. Wheel encoders (quadrature decoder in FPGA) — needed for odometry
3. Ultrasonic (HC-SR04 via GPIO) — needed for AEB
4. LiDAR (RPLidar A1 via UART/USB) — needed for AEB + future SLAM
5. GPS (u-blox M8 via UART) — needed for Phase 2

## Hardware Checklist

- [ ] CAN transceiver wired and terminated (120Ω at both ends)
- [ ] Mushroom E-stop button installed on cart frame (accessible to driver)
- [ ] Safety relay wired to motor contactor (NC circuit tested)
- [ ] Ultrasonic sensors mounted: front × 2, rear × 2, sides × 2 minimum
- [ ] LiDAR mounted at cart front (clear field of view, vibration-isolated)
- [ ] IMU mounted rigid to frame (minimize vibration coupling)
- [ ] Wheel encoders on rear axle (or motor shaft)

## Software Checklist

- [ ] ROS2 Humble installed on ARM PS (Ubuntu 22.04)
- [ ] `rplidar_ros` driver running
- [ ] `imu_tools` running (complementary filter)
- [ ] `rosserial` or custom CAN node running
- [ ] State machine node: INIT → MANUAL confirmed
- [ ] Watchdog heartbeat node running

## Tests (must pass before Phase 2)

| Test | Pass Condition |
|------|---------------|
| AEB trigger | Obstacle at 0.4m → cart stops in < 50ms |
| Watchdog | Kill ARM process → cart stops in < 100ms |
| E-stop | Press button at 10 km/h → power cut, cart stops |
| CAN priority | Inject AEB command while planner sends CONTINUE → AEB wins |
| False positives | 100m manual drive → zero unexpected AEB triggers |

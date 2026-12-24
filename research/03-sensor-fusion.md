# Sensor Fusion Research: Autonomous Golf Cart

**Platform:** AMD Xilinx Kria KV260 (Zynq UltraScale+ MPSoC — PL + ARM Cortex-A53 Linux)
**Goal:** Fuse 2D/3D LiDAR, ultrasonic, GPS, IMU, wheel encoders, and optional AI camera into a compact 32–128-feature state vector at ≥20 Hz in real time.

---

## Sensor Suite Overview & Recommended Hardware

### Recommended Bill of Materials

| Sensor | Recommended Part | Interface | Update Rate | Notes |
|---|---|---|---|---|
| 2D LiDAR | Slamtec RPLIDAR A2M12 | UART/USB | 10 Hz (8 K pts/scan) | Low cost, ROS2 driver mature |
| 3D LiDAR (optional) | Livox Mid-360 | Ethernet (UDP) | 10 Hz, 200 K pts/s | Non-repetitive scan; compact |
| IMU | Bosch BMI088 or InvenSense ICM-42688-P | SPI up to 10 MHz | 2 kHz raw | Low vibration noise, automotive-grade |
| Wheel encoders | Incremental quadrature, 1000 PPR | GPIO/FPGA counter | 10–50 kHz pulse | Differential pair for noise immunity |
| GPS (standard) | u-blox M9N (NEO-M9N) | UART NMEA / UBX | 25 Hz | 1.5 m CEP, good for open areas |
| GPS (RTK) | u-blox ZED-F9P | UART/USB UBX | 20 Hz | 1–2 cm CEP with NTRIP correction |
| Ultrasonic (bumper) | MaxBotix MB1013 or HC-SR04 | GPIO PWM/pulse | 25 Hz | 20 cm–7.6 m range |
| Short-range solid-state | Benewake TFMini-S | UART | 100 Hz | 0.1–12 m; better than HC-SR04 for outdoor |
| AI Camera | Luxonis OAK-D Lite | USB3 | 30 fps inference | Outputs detections only; no raw streaming |

### Key Architecture Principle

The Kria KV260 splits work between the **PS (ARM Linux)** and **PL (FPGA fabric)**:

- **PL side:** Hardware timestamping, UART/SPI receive FIFOs, encoder counters, ultrasonic trigger/echo timing, sector-distance compression of LiDAR point cloud.
- **PS side (Linux):** ROS2 node processes, EKF, GPS parsing, OAK-D USB pipeline, state vector assembly.

AXI4-Stream carries sensor data from PL to PS; AXI-Lite carries configuration registers and status.

---

## LiDAR Integration (2D/3D Options + FPGA Sector Processing)

### 2D LiDAR — RPLIDAR Series

**Hardware:** RPLIDAR A1 (2 K pts/s), A2M12 (8 K pts/s), or A3 (16 K pts/s). All use a 115200–256000 baud UART link.

**ROS2 Driver:**
- Package: `sllidar_ros2` (official Slamtec ROS2 package)
- Repo: https://github.com/Slamtec/sllidar_ros2
- Publishes `sensor_msgs/LaserScan` on `/scan`
- Works on ARM64 Linux (tested on Raspberry Pi 4, directly applicable to Kria PS)

**FPGA Sector Processing (PL-side):**

The RPLIDAR sends packets over UART. Each measurement is: `angle (float32)`, `distance (float32 mm)`, `quality (uint8)`.

PL-side Vitis HLS / VHDL block to compute **N-sector nearest obstacle distances:**

```
For each incoming point (angle θ, distance d):
    sector_id = floor(θ / (360 / N))   -- integer division, combinational
    if d < sector_min[sector_id] AND quality >= THRESHOLD:
        sector_min[sector_id] = d
On scan_complete pulse:
    latch sector_min[] → AXI4-Stream → PS DMA
    reset sector_min[] to MAX_RANGE
```

Recommended N = 24 sectors (15° each) → 24 float values per scan = 96 bytes at 10 Hz = < 1 KB/s.

**Reference IP approach:** Use Xilinx UART IP (AXI UART Lite) for receive, then connect to a custom HLS kernel for the sector-binning logic. Vitis HLS pragma `#pragma HLS PIPELINE II=1` ensures one point processed per clock.

- AMD Kria KV260 Robotics Starter Kit docs: https://www.xilinx.com/products/som/kria/kv260-vision-starter-kit.html
- Vitis HLS User Guide UG1399: https://docs.xilinx.com/r/en-US/ug1399-vitis-hls
- RPLIDAR SDK + Protocol spec: https://www.slamtec.com/en/Support#rplidar-a-series

### 3D LiDAR — Livox Mid-360

**Hardware:** Livox Mid-360 uses non-repetitive scanning (Lissajous pattern), Ethernet UDP, custom Livox SDK 2.0 protocol. 200 K pts/s, 360° horizontal, −7° to +52° vertical.

**ROS2 Driver:**
- Package: `livox_ros_driver2`
- Repo: https://github.com/Livox-SDK/livox_ros_driver2
- Publishes `livox_ros_driver2/CustomMsg` (timestamp + per-point flags) or `sensor_msgs/PointCloud2`
- Requires Livox-SDK2: https://github.com/Livox-SDK/Livox-SDK2

**PL-side for 3D:** Processing a full PointCloud2 on PL is complex. Preferred split: PS receives full cloud via Ethernet, PL handles timestamping. Use PCL (Point Cloud Library) on PS to compute sector distances. A lightweight approach on PS: bin points by azimuth angle and take per-sector minimum range from the bottom 10° elevation slice (ground-filtered).

**Velodyne VLP-16 (alternative):**
- ROS2 driver: `velodyne` package — https://github.com/ros-drivers/velodyne
- 100 K pts/s, 16 channels, Ethernet UDP
- Heavier and more expensive than Livox for golf cart use case; not recommended unless already available.

### FPGA Sector Processing — Design Detail

**AXI4-Stream Interface from UART receive to sector compute:**

```
[RPLIDAR UART] → [AXI UART Lite IP] → [AXI4-Stream FIFO] → [HLS Sector Kernel]
                                                                      ↓
                                                        [AXI4-Stream → HP port DMA]
                                                                      ↓
                                                            [PS Linux DMA buffer]
```

The HLS kernel parses the RPLIDAR binary protocol (sync byte `0xA5 0x5A`, then payload), extracts angle/distance, bins into sector array, and on `new_scan` flag DMA-pushes the sector array.

Latency: UART at 256 kbaud → 8 K points × 10 bytes = 80 KB/scan → ~3 ms parse time — well within 100 ms scan period.

---

## IMU + Encoder Dead Reckoning

### Sensor Choice

- **IMU:** Bosch BMI088 (6-DOF, SPI, 2 kHz). Low vibration noise floor (gyro: 0.014 °/s/√Hz, accel: 230 µg/√Hz). Automotive-grade, used in automotive ADAS.
  - Datasheet: https://www.bosch-sensortec.com/products/motion-sensors/imus/bmi088/
- **Encoder:** Quadrature incremental, e.g. US Digital E6 or AMT102-V. 1000 CPR → 0.36° resolution per count on a 100 mm wheel diameter → 0.31 mm arc resolution.

### Fusion Algorithm: Extended Kalman Filter (EKF)

**State vector for dead reckoning (bicycle model):**

```
x = [x_pos, y_pos, heading_ψ, v_linear, ω_yaw]ᵀ   (5-state)
```

**Process model (kinematic, Δt = 10 ms):**
```
x_pos  += v * cos(ψ) * Δt
y_pos  += v * sin(ψ) * Δt
ψ      += ω_imu * Δt            -- IMU yaw rate (gyro Z)
v      += a_x * Δt              -- IMU accel X (body frame)
ω      = ω_imu (direct)
```

**Measurement update:**
- Encoder: measures `v` (from wheel ticks / Δt) → update v state
- GPS: measures `[x_pos, y_pos]` → update position when available (1–25 Hz)
- IMU gyro: used directly as input (not measurement) for yaw rate

**Drift rates (typical):**
- Gyro-only integration: ~1°/min drift for MEMS grade
- Encoder + IMU fusion: ~0.1–0.5% distance error over 100 m
- With GPS updates at 10 Hz: bounded to GPS accuracy (~1.5 m)

**Embedded C++ Implementation — `robot_localization` ROS2 package:**
- Repo: https://github.com/cra-ros-pkg/robot_localization
- Provides `ekf_node` and `ukf_node`; subscribes to `sensor_msgs/Imu` and `nav_msgs/Odometry`; publishes `nav_msgs/Odometry` fused pose
- Runs on ARM Linux at ~1 kHz when configured for 2 sensors
- Config: `ekf.yaml` with per-sensor `[x, y, z, roll, pitch, yaw, vx, vy, vz, vroll, vpitch, vyaw, ax, ay, az]` boolean mask

**Bare-metal / RTOS alternative (no ROS2):**
- TinyEKF: https://github.com/simondlevy/TinyEKF — header-only C/C++ EKF, runs on 32-bit MCU
- Complementary filter (simpler, lower CPU): `ψ = α*(ψ + ω_gyro*dt) + (1-α)*ψ_encoder`; α = 0.98 typical; sufficient if heading drift < 2° over a golf course lap

**PL-side encoder counters:**
- Xilinx QEI (Quadrature Encoder Interface) IP or custom VHDL: https://github.com/Digilent/vivado-library
- Counter overflow handling at 32-bit wrap (~4 billion counts)
- Latch counter to AXI-Lite register on 10 ms timer interrupt → PS reads via `/dev/mem` or UIO

### Practical Drift Numbers

| Configuration | Position Error / 100 m | Heading Error / 60 s |
|---|---|---|
| IMU gyro only | 2–10 m | 1–5° |
| Wheel encoder only | 0.5–1 m (slip-dependent) | N/A |
| IMU + encoder EKF | 0.1–0.5 m | 0.1–0.5° |
| + GPS (10 Hz, 1.5 m) | Bounded to ~1.5 m | Bounded |
| + RTK GPS (10 Hz, 2 cm) | Bounded to ~5 cm | Bounded |

---

## GPS Integration & Accuracy

### Module Comparison

| Module | Accuracy (CEP) | Update Rate | Protocol | Cost | Use Case |
|---|---|---|---|---|---|
| u-blox NEO-M9N | 1.5 m | 25 Hz | UART NMEA / UBX | ~$30 | Standard outdoor |
| u-blox ZED-F9P | 1–2 cm (RTK) / 1.5 m (standalone) | 20 Hz | UART/USB UBX | ~$200 | High-precision |
| u-blox SAM-M10Q | 1.5 m | 18 Hz | UART | ~$15 | Budget option |
| Quectel LC29H | 1.5 cm (RTK) | 10 Hz | UART | ~$80 | Budget RTK |

**Recommendation for golf cart:**
- Use **ZED-F9P** if course mapping needs lane-level accuracy; subscribe to free NTRIP server (e.g., RTK2go.com) for corrections over LTE.
- Use **NEO-M9N** for cost-sensitive builds where dead reckoning fills gaps.

### UART/NMEA Parsing on Zynq Linux

Standard Linux approach: open `/dev/ttyPS0` or `/dev/ttyUSB0` at 115200 baud (or 460800 for high rate UBX), read NMEA sentences.

```c
// Minimal NMEA GGA parser (PS-side C)
// $GPGGA,hhmmss.ss,llll.ll,a,yyyyy.yy,a,x,xx,x.x,x.x,M,x.x,M,x.x,xxxx*hh
sscanf(sentence, "$GPGGA,%*s,%lf,%c,%lf,%c,", &lat_raw, &lat_hem, &lon_raw, &lon_hem);
lat_deg = floor(lat_raw / 100.0) + fmod(lat_raw, 100.0) / 60.0;
```

**ROS2 package:** `nmea_navsat_driver`
- Repo: https://github.com/ros-drivers/nmea_navsat_driver
- Publishes `sensor_msgs/NavSatFix` (lat, lon, alt, covariance)

**UBX binary protocol** (u-blox proprietary): better for high rate and RTK. Use `ublox_dgnss` ROS2 driver: https://github.com/Australian-Robotics/ublox_dgnss

**PPS (pulse-per-second) for timestamping:**
- Both M9N and ZED-F9P expose a 1 PPS GPIO pin.
- Wire PPS to Zynq PL GPIO → capture rising edge into a free-running 64-bit nanosecond counter → aligns all sensor timestamps to GPS time.
- Linux kernel PPS support: `CONFIG_PPS_CLIENT_GPIO` + `gpsd` with `ppscheck`.

**Update rates and latency:**
- NEO-M9N: up to 25 Hz in single-constellation mode; 10 Hz with GNSS=GPS+GLONASS+BeiDou
- ZED-F9P: up to 20 Hz; RTK fix latency ~1 s from cold start once NTRIP stream active
- UART latency: ~1 ms at 115200 baud for 100-byte NMEA sentence

---

## Ultrasonic Array Interfacing

### Sensor Comparison

| Sensor | Type | Range | Update Rate | Interface | Outdoor Use |
|---|---|---|---|---|---|
| HC-SR04 | Ultrasonic | 2 cm – 4 m | 25 Hz (40 ms cycle) | GPIO trigger+echo | Fair; wind/temp affects accuracy |
| MaxBotix MB1013 | Ultrasonic | 20 cm – 7.6 m | 10 Hz | PWM / analog / UART | Good |
| Benewake TFMini-S | ToF LiDAR | 10 cm – 12 m | 100 Hz | UART 115200 | Excellent |
| Benewake TF-Luna | ToF LiDAR | 20 cm – 8 m | 250 Hz | UART / I2C | Excellent |

**Recommendation:** Use **TFMini-S** for bumper sensors (front/rear) and **HC-SR04** only if budget is the primary constraint. TFMini-S is immune to temperature and humidity variations that degrade HC-SR04 at golf course ranges.

### HC-SR04 AXI GPIO Interface on Zynq PL

HC-SR04 protocol: 10 µs HIGH trigger pulse → sensor emits 8× 40 kHz bursts → echo pin HIGH for duration proportional to distance (d = echo_pulse_us × 0.034 / 2 cm).

```
PL timing block (VHDL / HLS):
  - 10 µs trigger generator: AXI-Lite write → starts pulse counter
  - Echo capture: 32-bit free-running counter timestamps rising/falling edge
  - Distance register: (fall_time - rise_time) × clk_period × 0.017 (cm)
  - Status register: VALID flag, TIMEOUT flag (>38 ms = no echo = >4 m)
```

**Xilinx AXI GPIO IP** (PG144): https://docs.xilinx.com/r/en-US/pg144-axi-gpio
- Two independent GPIO channels: Ch1 = trigger outputs (up to 8 sensors), Ch2 = echo inputs
- In Vivado block design, connect GPIO to EMIO or dedicated PL I/O

**Multiplexing 8 sensors:** Time-division multiplex with 60 ms inter-trigger spacing to avoid cross-talk. Cycle time for 8 sensors = 480 ms → effective rate ~2 Hz per sensor. Use TFMini-S (100 Hz each, independent) for applications requiring >10 Hz proximity.

**TFMini-S on PL:** Each sensor uses UART 115200 baud. 8× UART cores (AXI UART Lite, PG142) or one AXI Quad SPI converted to multi-UART. Alternatively, PS-side `/dev/ttyUL0`–`ttyUL7` through the AXI UART Lite IP chain. At 100 Hz × 9 bytes/frame × 8 sensors = 7.2 KB/s — well within PS UART bandwidth.

---

## AI Camera Compact Output Pipeline

### Luxonis OAK-D / OAK-D Lite

**Hardware:** Stereo depth (baseline 7.5 cm) + RGB, all processed on-device by Myriad X VPU (Intel Movidius). The OAK-D Lite costs ~$150.

**Key design principle:** Never stream raw frames to the decision loop. Instead configure a **DepthAI pipeline** that runs inference on-device and outputs only structured detections.

```python
# DepthAI pipeline — compact output only (no raw video to host)
import depthai as dai

pipeline = dai.Pipeline()
cam = pipeline.create(dai.node.ColorCamera)
cam.setPreviewSize(416, 416)
cam.setFPS(15)

nn = pipeline.create(dai.node.MobileNetSpatialDetectionNetwork)
nn.setBlobPath("mobilenet_ssd_openvino_2021.4_6shave.blob")
nn.setConfidenceThreshold(0.5)
nn.setBoundingBoxScaleFactor(0.5)
nn.setDepthLowerThreshold(100)   # mm
nn.setDepthUpperThreshold(5000)  # mm

stereo = pipeline.create(dai.node.StereoDepth)
stereo.setDefaultProfilePreset(dai.node.StereoDepth.PresetMode.HIGH_DENSITY)

# Wiring
cam.preview.link(nn.input)
stereo.depth.link(nn.inputDepth)

xout = pipeline.create(dai.node.XLinkOut)
xout.setStreamName("detections")
nn.out.link(xout.input)   # Only SpatialDetectionNetwork results, NOT frames
```

**Output per frame:** List of `SpatialImgDetection` objects each containing:
- `label` (int): class index
- `confidence` (float): 0–1
- `spatialCoordinates.x/y/z` (float, mm): 3D position in camera frame

For the state vector, extract: `closest_obstacle_class`, `closest_obstacle_distance_m`, `lane_offset_m` (if lane detection model used).

**USB3 bandwidth:** Raw 1080p = ~600 MB/s; detection-only output = ~1 KB/frame × 30 fps = 30 KB/s — three orders of magnitude reduction.

**DepthAI SDK:** https://github.com/luxonis/depthai
**DepthAI documentation:** https://docs.luxonis.com/en/latest/

### Hailo-8L (alternative)

The **Hailo-8L M.2** accelerator (26 TOPS) can be plugged into the KV260 via PCIe (via M.2 adapter). The Hailo-8L + KV260 combination is explicitly supported in AMD's KV260 robotics reference designs.

- Hailo TAPPAS inference framework: https://github.com/hailo-ai/tappas
- Output: GStreamer pipeline with `hailofilter` element that appends JSON metadata (class, bbox, confidence) to video buffers; a `hailostreamrouter` can split metadata from frames.
- Latency: <5 ms inference for YOLOv5s at 30 fps

**Preferred for KV260:** Hailo-8L via PCIe keeps inference on a co-processor, leaving Kria PL free for sensor timestamping and OAK-D USB free for stereo depth. Use either, not both.

### Lane Detection Output

If a lane-detection model (e.g., Ultra-Fast Lane Detection v2) runs on OAK-D or Hailo-8L, output a single `lane_offset_m` and `lane_curvature_1/m` scalar to the state vector. Do not pass pixel coordinates into the EKF.

---

## Hardware Timestamping Strategy

### Problem

Each sensor has its own clock domain and latency:
- RPLIDAR: ~3 ms parse latency per scan
- IMU: SPI DMA, ~100 µs latency
- GPS: NMEA sentence latency ~20 ms after fix epoch
- Ultrasonic: 1–38 ms measurement window
- OAK-D: USB transfer + pipeline latency ~30–50 ms

Without unified timestamps, fusing measurements that arrived at different real-world times corrupts EKF state.

### Solution: Free-Running PL Counter + PPS Alignment

**Step 1 — PL nanosecond counter:**
Instantiate a 64-bit free-running counter clocked at 200 MHz (5 ns resolution) in PL. This counter never wraps within any single drive session (2^64 × 5 ns ≈ 2900 years).

```vhdl
-- PL timestamp counter (VHDL snippet)
process(clk_200mhz)
begin
  if rising_edge(clk_200mhz) then
    timestamp_ns <= timestamp_ns + 5;  -- 5 ns per tick at 200 MHz
  end if;
end process;
```

**Step 2 — GPS PPS alignment:**
On GPS PPS rising edge (accurate to ±50 ns for NEO-M9N, ±10 ns for ZED-F9P):
1. Latch PL counter into `pps_latch_ns` register (AXI-Lite read by PS)
2. PS reads `pps_latch_ns` and current GPS UTC time (from NMEA/UBX)
3. Compute offset: `offset_ns = gps_utc_epoch_ns - pps_latch_ns`
4. All subsequent timestamps: `utc_ns = raw_pl_counter_ns + offset_ns`

**Step 3 — Per-sensor capture:**
Each PL peripheral (UART receiver, SPI DMA, encoder, HC-SR04 echo) captures the PL counter at the moment of the data-ready event:
- UART: on last stop bit of complete RPLIDAR packet → latch timestamp
- SPI: on CS de-assert after IMU burst → latch timestamp
- Encoder: on each index pulse or on 10 ms timer tick → latch timestamp
- HC-SR04: on echo rising edge → latch timestamp
- OAK-D: PS applies offset from USB receive time + known pipeline latency constant

**Step 4 — EKF time-indexed updates:**
PS EKF node maintains a measurement queue sorted by capture timestamp. Each update call uses `Δt = current_state_time - measurement_capture_time`. This is the standard "out-of-sequence measurement" pattern used in `robot_localization`.

### Reference Architecture

```
GPS PPS ──────────────────────────────────────────────────────► PPS latch reg
                                                                        │
[200 MHz free-running counter] ──► all PL peripheral timestamp latches  │
         │                                                              │
         └──► AXI-Lite ──► PS Linux                                    │
                              │                                         │
                              └── offset computation ◄──────────────────
                                       │
                                  UTC-aligned timestamp
                                  applied to all sensor msgs
```

**Linux kernel support:** `CONFIG_IEEE1588` PTP hardware clock (PHC) can optionally discipline the PL counter via the Ethernet PTP timestamper if Ethernet is used for LiDAR (Livox, Velodyne).

**Reference — time synchronization in ROS2:**
- ROS2 `use_sim_time` = false; use `chrony` on PS Linux to track GPS PPS via `gpsd` + `chrony refclock PPS`.
- Each ROS2 message `header.stamp` set to `rclcpp::Clock(RCL_ROS_TIME).now()` after PPS discipline.
- ROS2 time sync docs: https://design.ros2.org/articles/clock_and_time.html

---

## Key Findings & Recommendations

### 1. LiDAR

- **For 2D:** RPLIDAR A2M12 is the best cost/performance choice. Use `sllidar_ros2` driver on PS + a Vitis HLS sector-binning kernel on PL. 24 sectors at 10 Hz → 240 distance values/s, 96 bytes/scan.
- **For 3D:** Livox Mid-360 provides the best point density for the price on a golf cart. Full cloud processing on PS (ARM) is feasible with PCL at 10 Hz; PL not needed for point processing.
- **FPGA advantage:** Only use PL for LiDAR if you need sub-millisecond sector computation, e.g., for hard-real-time collision braking at >20 Hz. Otherwise, PS is sufficient.

### 2. Dead Reckoning

- Use `robot_localization` `ekf_node` with `IMU` + `Odometry` inputs. Sensor mask: enable yaw rate (IMU), Vx (encoder), and GPS [x, y] when available.
- PL-side quadrature counter handles encoder at kHz rates; PS reads counter at 100 Hz.
- Expect 0.1–0.5 m position error per 100 m without GPS. With NEO-M9N at 25 Hz, error is bounded to ~1.5 m. With ZED-F9P RTK, bounded to ~5 cm.

### 3. GPS

- **Standard use:** NEO-M9N via UART NMEA at 115200 baud, 10–25 Hz. Use `nmea_navsat_driver` ROS2 package.
- **High accuracy:** ZED-F9P with NTRIP RTK. Requires LTE modem or WiFi for correction stream. 1–2 cm accuracy when in RTK-fixed state.
- PPS pin is essential for timestamping — wire to Zynq PL GPIO on both modules.

### 4. Ultrasonics

- Replace HC-SR04 with **TFMini-S** wherever budget allows. HC-SR04 is unreliable above 2 m in wind and prone to false echoes on golf carts moving >5 km/h.
- For bumper coverage: 4 × TFMini-S front, 2 × rear, 2 × sides = 8 sensors. 8 × AXI UART Lite cores in PL, each DMA to PS at 100 Hz = 800 distance readings/s.

### 5. AI Camera

- **OAK-D Lite:** Best choice for combined stereo depth + detection at low cost. DepthAI spatial detection pipeline outputs class + 3D position, not raw video. Plug into PS USB3.
- **Hailo-8L:** Better if inference throughput is the bottleneck (e.g., running YOLOv8 at 60 fps). Plugs into KV260 PCIe slot. AMD provides reference design.
- Do not fuse camera-detected distances directly into EKF positional state. Use as a **soft constraint** or separate obstacle layer with the LiDAR grid.

### 6. State Vector Design (32–64 features recommended)

```
Pose (6):       x, y, z, roll, pitch, yaw
Velocity (3):   vx, vy, ω_yaw
GPS quality (3): lat_err, lon_err, fix_type (0=none,1=2D,2=3D,3=RTK)
LiDAR sectors:  24× nearest_obstacle_m (24 floats)
Ultrasonic (8): 8× range_m
AI camera (3):  nearest_class, nearest_dist_m, lane_offset_m
Sensor health (8): bitmask — lidar_ok, imu_ok, gps_ok, enc_ok, us[4]_ok
```
Total: 6 + 3 + 3 + 24 + 8 + 3 + 8 = **55 features** — within the 32–128 target.

### 7. Sensor Health Monitoring

Each sensor gets a watchdog counter reset on each valid message. If counter exceeds `TIMEOUT_THRESHOLD`:
- LiDAR: 500 ms timeout → set `lidar_ok = 0`, freeze sector values at last known, expand EKF LiDAR covariance
- IMU: 20 ms timeout → set `imu_ok = 0`, fall back to encoder-only odometry; this is the most critical failure
- GPS: 2 s timeout → set `gps_ok = 0`, EKF position uncertainty grows; halt if uncertainty > 5 m
- Encoder: 100 ms timeout (no pulses when moving) → set `enc_ok = 0`; dead reckoning degrades severely
- Ultrasonic: 200 ms timeout → set sensor bit `= 0`, hold last valid reading for 1 s then set to `MAX_RANGE`

**Graceful degradation policy:**
- `imu_ok=0` → STOP. No safe dead reckoning without yaw rate.
- `lidar_ok=0` AND speed > 3 km/h → reduce speed to 3 km/h, rely on ultrasonics for obstacle avoidance.
- `gps_ok=0` → continue with dead reckoning for up to 30 s before triggering geofence check.
- Any ultrasonic failure → warning only; sensor redundancy covers the gap.

### 8. Software Stack Summary

| Component | Library/Package | Language |
|---|---|---|
| OS | Ubuntu 22.04 (Kria certified) | — |
| Middleware | ROS2 Humble | C++ / Python |
| EKF | robot_localization | C++ |
| LiDAR 2D | sllidar_ros2 | C++ |
| LiDAR 3D | livox_ros_driver2 | C++ |
| GPS | nmea_navsat_driver / ublox_dgnss | C++ |
| AI Camera | DepthAI (depthai-python) | Python |
| PL design | Vivado 2023.1 + Vitis HLS | VHDL / C++ |
| State vector assembly | Custom ROS2 node | C++ |

---

## Source URLs

1. AMD Kria KV260 Robotics Starter Kit: https://www.xilinx.com/products/som/kria/kv260-vision-starter-kit.html
2. AMD Kria KV260 Getting Started (Ubuntu): https://www.xilinx.com/support/documentation-navigation/design-hubs/dh0092-kria-som-design-hub.html
3. Vitis HLS User Guide UG1399: https://docs.xilinx.com/r/en-US/ug1399-vitis-hls
4. AXI GPIO Product Guide PG144: https://docs.xilinx.com/r/en-US/pg144-axi-gpio
5. AXI UART Lite Product Guide PG142: https://docs.xilinx.com/r/en-US/pg142-axi-uartlite
6. Slamtec RPLIDAR ROS2 driver (sllidar_ros2): https://github.com/Slamtec/sllidar_ros2
7. Slamtec RPLIDAR SDK and protocol: https://www.slamtec.com/en/Support#rplidar-a-series
8. Livox ROS2 driver (livox_ros_driver2): https://github.com/Livox-SDK/livox_ros_driver2
9. Livox SDK2: https://github.com/Livox-SDK/Livox-SDK2
10. Velodyne ROS2 driver: https://github.com/ros-drivers/velodyne
11. robot_localization ROS2 (EKF/UKF): https://github.com/cra-ros-pkg/robot_localization
12. TinyEKF (embedded C/C++): https://github.com/simondlevy/TinyEKF
13. NMEA NavSat Driver ROS2: https://github.com/ros-drivers/nmea_navsat_driver
14. u-blox DGNSS ROS2 driver: https://github.com/Australian-Robotics/ublox_dgnss
15. u-blox NEO-M9N product page: https://www.u-blox.com/en/product/neo-m9n-module
16. u-blox ZED-F9P product page: https://www.u-blox.com/en/product/zed-f9p-module
17. Bosch BMI088 IMU datasheet: https://www.bosch-sensortec.com/products/motion-sensors/imus/bmi088/
18. Benewake TFMini-S datasheet: https://www.benewake.com/en/tfminis.html
19. Luxonis OAK-D Lite: https://shop.luxonis.com/products/oak-d-lite-1
20. DepthAI SDK documentation: https://docs.luxonis.com/en/latest/
21. DepthAI GitHub: https://github.com/luxonis/depthai
22. Hailo-8L TAPPAS framework: https://github.com/hailo-ai/tappas
23. Hailo KV260 reference design: https://www.hailo.ai/developer-zone/documentation/
24. Xilinx Digilent QEI IP (encoder): https://github.com/Digilent/vivado-library
25. ROS2 clock and time design: https://design.ros2.org/articles/clock_and_time.html
26. RTK2go NTRIP caster (free): https://rtk2go.com/
27. GPSD + PPS Linux integration: https://gpsd.gitlab.io/gpsd/gpsd-time-service-howto.html
28. Robot Operating System 2 (Humble) documentation: https://docs.ros.org/en/humble/index.html

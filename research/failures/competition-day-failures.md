# Competition-Day Failure Runbook
**GolfDrex / KV260 Autonomous Golf Cart**
*Last updated: 2026-12-24*

---

## How to Use This Document

Work top-to-bottom before the run (§1 checklist).  
During a failure, jump to the matching §2–§6 section.  
If you cannot fix it in the allocated time-box, execute §7 Minimum Viable Run.

Time-boxes: **2 min** = abort or accept. **10 min** = field fix attempt. **30 min** = pre-run window.

---

## §1 — Pre-Run 30-Minute Checklist

Run in this order. Each item has a pass criterion and a fallback.

### 1.1 Hardware (10 min)

| # | Check | Pass criterion | Fallback |
|---|-------|---------------|----------|
| H1 | SD card seated in KV260 slot | Card clicks in, slot LED blinks on power | Swap to spare SD card |
| H2 | LiDAR power + USB/Ethernet | `ip link` or `lsusb` shows device | Reseat cable; try spare USB cable |
| H3 | CAN transceiver power | 12 V on CAN board measured with multimeter | Check fuse on CAN rail |
| H4 | Motor controller estop loop | Estop button released; controller shows green | Do not proceed with red estop |
| H5 | Battery voltage | ≥ 48 V on display (or ≥ 90 % SoC) | Abort if < 42 V; swap battery pack |
| H6 | Steering servo response | Manual jog left/right moves wheels | Check servo PWM cable continuity |

### 1.2 Software boot (10 min)

```
# On KV260 (SSH from operator laptop):
systemctl is-active ros2_bringup.service   # expect: active
ros2 topic list | grep -c '/'              # expect: ≥ 10 topics
ros2 topic hz /scan --once                # expect: ~10 Hz for RPLidar
ros2 topic hz /imu/data --once            # expect: ~100 Hz
cansend can0 000#DEADBEEF                 # expect: no error
```

### 1.3 Localisation (5 min)

```
# Verify map loaded:
ros2 topic echo /map --once | head -5     # expect: header.frame_id: "map"

# Set initial pose from measured start-line position:
ros2 topic pub -1 /initialpose geometry_msgs/PoseWithCovarianceStamped \
  '{header: {frame_id: map}, pose: {pose: {position: {x: X.XX, y: Y.YY, z: 0.0},
  orientation: {w: 1.0}}, covariance: [0.25,0,0,0,0,0, ...]}}'

# Confirm in RViz: particle cloud must be tight (< 0.5 m spread)
```

### 1.4 Final go/no-go

- [ ] `/tf` tree complete (`map → odom → base_link → laser`)
- [ ] No `ERROR` or `FATAL` lines in `journalctl -u ros2_bringup -n 50`
- [ ] Waypoints loaded and goal published (`/goal_pose` or action server)
- [ ] AEB test: place hand 30 cm from ultrasonic — cart must not move
- [ ] Operator has kill-switch transmitter **in hand**, switch confirmed ARMED

---

## §2 — Pre-Run Setup Failures

### 2.1 KV260 SD card fails to boot at competition site

**Symptoms:** No SSH reachable after 90 s; heartbeat LED not blinking; UART shows `unable to mount /`.

**Cause pool:**
- Vibration during transport unseated card → reseat
- Card corrupted during last power-off (pulled power mid-write) → spare card
- Site power is 240 V / 50 Hz and USB-C PD adapter mismatches → check adapter rating

**Fix sequence (2 min):**
1. Power off → reseat SD card → power on → wait 90 s → retry SSH.
2. No joy → swap spare SD card (pre-imaged at home, stored in anti-static bag).
3. No spare → boot from USB SSD if `boot_mode[1:0]` jumpers set for USB boot (check KV260 HW guide §3.4).

**Prevention:** After every session, `shutdown -h now` from SSH — never pull power. Keep one spare card imaged and sealed.

---

### 2.2 ROS2 nodes fail to launch

**Symptoms:** `systemctl status ros2_bringup` shows `failed`; `ros2 topic list` returns nothing or < 5 topics.

**Likely causes and fixes:**

```bash
# Check what failed:
journalctl -u ros2_bringup -n 80 --no-pager

# Dependency missing (shared library not found):
#   Error: "error while loading shared libraries: libopencv_core.so.4.5"
sudo apt-get install -y ros-humble-cv-bridge   # or the specific package

# Port conflict (another node stole DDS port):
#   Error: "bind: Address already in use"
sudo ss -lnup | grep 7400           # find squatter
sudo kill -9 <PID>

# Environment not sourced:
#   Error: "ros2: command not found" in service log
# Add to /etc/systemd/system/ros2_bringup.service:
#   EnvironmentFile=/etc/ros2_env
# where /etc/ros2_env contains: PATH=..., ROS_DOMAIN_ID=0, etc.
sudo systemctl daemon-reload && sudo systemctl restart ros2_bringup
```

**Shortcut:** carry a USB stick with `apt` cache of all required ROS2 packages (`apt-offline`); shortcut: only covers known deps, new installs need internet, so pre-verify at home the night before.

---

### 2.3 LiDAR driver doesn't find device

**Symptoms:** `ros2 topic hz /scan` shows 0 Hz; driver node prints `open /dev/ttyUSB0: No such file or directory` or `open /dev/lidar: Permission denied`.

**Fix sequence:**

```bash
# 1. Find actual device node:
ls /dev/ttyUSB* /dev/ttyACM*   # for serial LiDAR (RPLidar A/C/S series)
ls /dev/lidar                  # symlink if udev rule exists

# 2. If symlink missing (udev rule not installed):
echo 'SUBSYSTEM=="tty", ATTRS{idVendor}=="10c4", ATTRS{idProduct}=="ea60", SYMLINK+="lidar", MODE="0666"' \
  | sudo tee /etc/udev/rules.d/99-lidar.rules
sudo udevadm control --reload && sudo udevadm trigger

# 3. If device is at /dev/ttyUSB1 instead of ttyUSB0 (another USB device claimed USB0):
#   Edit launch file or set param:
ros2 param set /rplidar_node serial_port /dev/ttyUSB1
# or for Ethernet LiDAR (Ouster/Velodyne), confirm IP:
ping 192.168.1.201   # adjust to your LiDAR IP

# 4. Permissions shortcut if no time for udev:
sudo chmod 666 /dev/ttyUSB1   # shortcut: does not survive reboot, fix udev later
```

---

### 2.4 AMCL can't load map

**Symptoms:** `map_server` exits immediately; `/map` topic never publishes; AMCL logs `Failed to load map`.

**Causes and fixes:**

```bash
# 1. Wrong path in launch file (absolute path baked in, different on competition laptop):
#    Fix: use $(find <pkg>) or a ROS2 parameter file with relative paths.
#    Quick override:
ros2 run nav2_map_server map_server --ros-args -p yaml_filename:=/home/ubuntu/maps/course.yaml

# 2. PGM file corrupted (check):
file /home/ubuntu/maps/course.pgm   # expect: "Netpbm image data, size = NxM"
# If corrupt: restore from backup on USB stick.

# 3. YAML resolution mismatch:
#    Open course.yaml, verify: resolution: 0.05  (not 0.5 or 5.0)
#    Wrong resolution = map loads but cart thinks it's 10x bigger/smaller.

# 4. Coordinate frame mismatch:
#    course.yaml must have: frame_id: map  (not "odom" or "world")
```

**Always keep:** a copy of `maps/` on the operator laptop AND a USB stick. Never rely on a single copy.

---

### 2.5 CAN interface not up

**Symptoms:** `cansend can0 000#1122` returns `can0: No such device` or `RTR set without data`.

**Fix sequence:**

```bash
# Check if kernel module loaded:
lsmod | grep can          # expect: can_raw, can, mcp251x (or gs_usb for PEAK/Kvaser USB adapter)

# Load if missing:
sudo modprobe can_raw
sudo modprobe mcp251xfd   # for SPI-connected MCP2517FD on KV260 PMOD

# Bring up with correct baud (250 kbps is golf cart ECU default; verify with ECU docs):
sudo ip link set can0 type can bitrate 250000
sudo ip link set can0 up

# Verify TX works:
candump can0 &
cansend can0 18FF5000#0102030405060708
# If nothing appears in candump: check termination resistors (120 Ω each end)

# Wrong baud rate symptom: bus-off errors in `ip -details link show can0`
# Fix: bring down, change bitrate, bring up:
sudo ip link set can0 down
sudo ip link set can0 type can bitrate 500000   # try 500k if 250k fails
sudo ip link set can0 up
```

**CAN loopback test (self-test without ECU connected):**

```bash
sudo ip link set can0 type can bitrate 250000 loopback on
sudo ip link set can0 up
candump can0 &
cansend can0 000#DEADBEEF
# Must see own message echoed back
```

---

### 2.6 Initial pose wrong — AMCL starts 2 m off

**Symptoms:** Particle cloud in RViz is 2 m away from actual cart position; cart immediately curves off path.

**Root cause:** Start-line reference point was measured to wrong landmark, or map origin differs from practice map.

**Fix (2 min, do not skip):**

```bash
# Method A — 2D Pose Estimate in RViz (fastest):
#   Click "2D Pose Estimate" → click on actual cart position on map → drag to heading.
#   Watch particle cloud collapse. If it doesn't collapse within 5 s, cart is too far off:

# Method B — CLI with measured coords:
# Measure cart center in map frame (count grid squares × resolution):
ros2 topic pub -1 /initialpose geometry_msgs/PoseWithCovarianceStamped '{
  header: {frame_id: "map"},
  pose: {
    pose: {
      position: {x: 2.30, y: 1.10, z: 0.0},
      orientation: {x: 0.0, y: 0.0, z: 0.0, w: 1.0}
    },
    covariance: [0.5, 0,0,0,0,0, 0,0.5,0,0,0,0, 0,0,0,0,0,0,
                 0,0,0,0,0,0, 0,0,0,0,0,0, 0,0,0,0,0,0.1]
  }
}'

# Method C — Large covariance recovery (AMCL global localisation):
ros2 service call /reinitialize_global_localization std_srvs/srv/Empty
# This spreads particles over entire map. Cart must remain still for ~5 s.
# Requires laser scan to have enough distinctive features; open field = unreliable.
```

**Prevention:** Mark start-line position on map image with a pixel annotation. Tape a physical marker to the ground. Record `x, y, theta` in this document before competition.

**Start-line coords (fill in before competition):**

```
x: ___.___ m
y: ___.___ m
yaw: ___.___ rad   (0 = +X direction, positive = CCW)
```

---

## §3 — Environmental Failures

### 3.1 Rain — LiDAR degradation and ultrasonic drop

**What happens:**
- 2D LiDAR (RPLidar): rain droplets return false short-range hits; scan appears to have random 0.1–0.5 m blobs. AMCL matches these blobs against walls that don't exist → delocalization.
- Ultrasonic sensors: water on transducer face damps membrane vibration → range drops 20–40 %; AEB may falsely trigger.

**Field mitigations:**

```
LiDAR:
- Increase min_range filter: raise laser_min_range from 0.15 m to 0.30 m in nav2_params.yaml
- Increase AMCL z_hit weight, decrease z_short:
    z_hit: 0.90   z_short: 0.02   z_max: 0.05   z_rand: 0.03
- Reduce max_particles to 500 to speed up filter convergence

Ultrasonic:
- Raise AEB trigger distance +10 cm to compensate for reduced range
- Wipe transducer faces with dry cloth before run
- If rain heavy: disable ultrasonic AEB, rely on LiDAR-only obstacle detection
  (edit safety_node params or set param at runtime):
  ros2 param set /safety_node ultrasonic_enabled false
```

**Risk:** disabling ultrasonic removes the last-resort close-range stop. Only do this if LiDAR scan rate ≥ 10 Hz and you have confirmed AEB still triggers at 0.4 m from LiDAR data.

---

### 3.2 Bright sunlight — IR interference

**What happens:**
- RPLidar and similar triangulation-based units use 905 nm laser. Direct sunlight (which peaks ~700–900 nm) saturates the CMOS sensor → scan returns `inf` or 0 at certain angles.
- Ultrasonic: not affected by light, but if shadows move across ground rapidly (spectators walking), the rapid AEB arm/disarm cycle can jitter speed.

**Field mitigations:**

```
- Rotate cart heading 90° at start if sun is directly in LiDAR's sweep plane
  (affects only ~30° sector; enough to still localise on remaining 330°)
- In RPLidar launch params: set angle_compensate: true (averages adjacent readings)
- For Ouster/Velodyne: firmware "solar mode" reduces sensitivity in high-IR conditions
  (check your specific firmware version)
- Note invalid scan angles in map: weight those sectors lower in AMCL if param available
```

---

### 3.3 Wind — cross-track error growth

**What happens:** Cart body acts as a sail; 15–20 km/h crosswind imparts ~20–50 N lateral force. PID cross-track correction saturates if tuning was done in calm conditions.

**Field mitigations:**

```
# Increase cross-track P gain on competition day if wind > 15 km/h:
ros2 param set /controller_server.FollowPath.plugin_name xy_goal_tolerance 0.15
# or if using Pure Pursuit / MPPI — increase max lateral velocity:
ros2 param set /controller_server.FollowPath.max_vel_y 0.3   # if holonomic model

# For non-holonomic (golf cart): reduce lookahead distance so controller reacts faster:
ros2 param set /controller_server.FollowPath.lookahead_dist 0.8  # from default 1.5
```

**Shortcut:** these are runtime param changes; they do not persist across restarts. Write them to `nav2_params_windy.yaml` and pass with `--params-file` on launch.

---

### 3.4 Course surface different from practice

**What happens:** Wet grass → lower friction → wheels slip → odometry overestimates distance → `odom → base_link` transform drifts faster → AMCL works harder to compensate.

**Field mitigations:**

```
# Increase odom noise params in AMCL (allow more uncertainty in odometry):
# In nav2_params.yaml, under amcl:
alpha1: 0.5    # was 0.2  — rotation noise from rotation
alpha2: 0.5    # was 0.2  — rotation noise from translation
alpha3: 0.5    # was 0.2  — translation noise from translation
alpha4: 0.5    # was 0.2  — translation noise from rotation

# If slope is steeper than expected:
# - LiDAR tilt changes effective scan plane → ghost walls may appear
# - Mitigate: add a 2° static pitch correction in the LiDAR → base_link TF if known
```

**Uphill performance note:** At 15 km/h speed cap, verify motor controller has enough current headroom on a slope. Check controller datasheet for continuous torque at competition voltage (may need to reduce max speed to 10 km/h on grades > 5°).

---

### 3.5 Spectators or marshals in path zone

**AEB must handle this.** If it doesn't trigger:

```
1. Operator presses e-stop (kill switch) IMMEDIATELY.
2. Do not attempt recovery with people present.
3. Wait for marshal clearance, then:
   - Re-arm e-stop
   - Re-send goal (the Nav2 action server retains last goal after e-stop if node didn't crash)
   - Or reinitiate from §4.1 recovery procedure
```

**This is a safety hard-stop, not a failure to recover from autonomously.**

---

## §4 — Mid-Run Failures

### 4.1 Cart stops unexpectedly — AEB false positive

**Symptoms:** Cart decelerates to 0 and stays stopped; no obstacle visible; `/scan` shows clear path.

**Likely causes:**
- Grass tuft or ground dip read as obstacle (LiDAR scan plane hits ground at ±2° misalignment)
- Ultrasonic transient noise spike (wet ground, metal fence nearby)
- AEB timer didn't clear after transient obstacle cleared

**Recovery (2 min):**

```bash
# 1. Verify path is clear (operator visual check).
# 2. Reset AEB latch if your safety node uses one:
ros2 service call /safety_node/reset_aeb std_srvs/srv/Empty

# 3. If AEB was triggered by LiDAR ground hit (common in long grass):
#    Increase min_obstacle_height filter in costmap params:
ros2 param set /local_costmap/local_costmap obstacle_min_range 0.20

# 4. If cart still won't move: check if Nav2 replanner timed out and cleared goal:
ros2 topic pub -1 /goal_pose geometry_msgs/PoseStamped '{
  header: {frame_id: "map"},
  pose: {position: {x: NEXT_WP_X, y: NEXT_WP_Y, z: 0.0},
         orientation: {w: 1.0}}}'
```

**Long-term fix:** Adjust LiDAR mount tilt angle. 0° is nominal; mount at +1° upward tilt to clear 10 cm grass at 3 m range.

---

### 4.2 Cart leaves path — AMCL delocalization

**Symptoms:** Cart heading diverges from path; RViz shows particle cloud spread > 1 m; `/amcl_pose` covariance trace > 0.5 m².

**Decision tree:**

```
Cart still moving?
├─ YES → operator e-stop immediately (prevent further position error)
└─ NO → skip to recovery

Is course feature-rich nearby? (walls, fences, defined edges)
├─ YES → attempt AMCL recovery in place (§4.2a)
└─ NO (open field) → manual drive to known landmark, then re-pose (§4.2b)
```

**§4.2a — AMCL recovery in place (2 min):**

```bash
# Temporarily raise particle count for faster convergence:
ros2 param set /amcl max_particles 5000

# Request global localization:
ros2 service call /reinitialize_global_localization std_srvs/srv/Empty

# Keep cart still for 5–10 s while AMCL converges
# Watch particle cloud in RViz — must converge to single cluster

# After convergence, reduce particles back:
ros2 param set /amcl max_particles 2000
```

**§4.2b — Manual re-pose at known landmark (5 min):**

```bash
# 1. Operator manually drives cart to nearest map landmark (corner of path, start/finish)
# 2. Set pose to that landmark's known coordinates:
ros2 topic pub -1 /initialpose geometry_msgs/PoseWithCovarianceStamped \
  '{header: {frame_id: "map"}, pose: {pose: {position: {x: LM_X, y: LM_Y}},
   covariance: [0.1,...]}}'
# 3. Re-enable autonomous mode and resume goal
```

**Landmark coordinates (fill in before competition):**

```
Landmark A (start line):       x: ___, y: ___
Landmark B (first waypoint):   x: ___, y: ___
Landmark C (turnaround point): x: ___, y: ___
```

---

### 4.3 Cart hits 15 km/h speed cap — can't reach checkpoint in time

**What happens:** Planner tries to route at max allowed speed; CAN speed limiter hard-caps at 15 km/h; time to complete is determined by path length / 15 km/h.

**If the issue is path length (too long due to replanning):**

```bash
# Check if obstacle inflation is making the path unnecessarily long:
ros2 param set /global_costmap/global_costmap inflation_radius 0.3  # reduce from 0.5
# This shrinks the inflation zone so global planner finds shorter routes near edges
```

**If the issue is the speed cap itself:**
- The 15 km/h cap is a **competition rule** — do not raise it.
- Pre-plan: measure course length, compute time at 15 km/h, verify against competition time limit. Add 20 % margin for replanning detours.

---

### 4.4 Battery depletes mid-run

**Symptoms:** Motor controller fault LED; CAN message `0x18FF5001` byte 3 = undervoltage code; cart slows to crawl.

**Immediate recovery:**

```
1. Operator e-stop.
2. Measure battery terminal voltage.
   < 42 V on 48 V pack → dead cell; run is over for this battery.
3. Swap battery pack if spare available (time: 5–10 min depending on mount).
```

**Prevention:**
- Charge to 100 % the night before. Recheck voltage morning of competition.
- Cold weather (< 5 °C) reduces LiFePO4 capacity by 15–20 %. Budget for this.
- Rough estimate: 48 V × 100 Ah pack × 0.80 usable = 3840 Wh. Golf cart motor at 15 km/h draws ~800–1200 W. Runtime = ~3–4 hours. A competition run should use < 10 % capacity.

---

### 4.5 Communication loss — operator laptop can't reach cart

**Symptoms:** SSH drops; RViz loses topics; `ping 192.168.X.X` times out.

**Decision tree:**

```
Can you ping the cart?
├─ YES → ROS2 DDS issue, not network
│         ros2 daemon stop && ros2 daemon start
│         Check ROS_DOMAIN_ID matches on both machines
└─ NO → Network issue
         ├─ WiFi (access point) → move closer; switch to 5 GHz / 2.4 GHz band
         ├─ Direct WiFi (ad-hoc) → power-cycle adapter: ip link set wlan0 down && up
         └─ Ethernet tether → reseat cable, check link LED
```

**Safety behaviour:** The cart must continue the current run safely without operator communication. This requires a watchdog:

```python
# In your safety_node: if no /cmd_vel or heartbeat for 3 s → stop
# Verify this works BEFORE competition: pull Ethernet mid-run in practice
```

If the cart stops on comms loss: approach on foot, e-stop, then reconnect.

---

## §5 — Competition Recovery Procedures

### 5.1 Restart AMCL mid-course without full reboot

```bash
# Kill only the AMCL node (others keep running):
ros2 node kill /amcl

# Relaunch AMCL with same params:
ros2 run nav2_amcl amcl --ros-args --params-file /home/ubuntu/config/nav2_params.yaml &

# Reset initial pose (use last known good position, or manual measurement):
ros2 topic pub -1 /initialpose ...  # see §2.6

# Confirm lifecycle state (Nav2 uses managed nodes):
ros2 lifecycle get /amcl                    # expect: active
ros2 lifecycle set /amcl activate           # if not active
```

---

### 5.2 Take manual control during autonomous run

**Method A — Hardware e-stop (always works, recommended):**
```
1. Press e-stop button on transmitter.
2. This cuts PWM/CAN drive signal at the motor controller level.
3. Cart coasts to stop. Cart is now manually drivable via RC transmitter.
```

**Method B — Software only (use only if e-stop unavailable):**
```bash
# Publish zero velocity to override Nav2:
ros2 topic pub /cmd_vel geometry_msgs/Twist '{linear: {x: 0.0}, angular: {z: 0.0}}'

# Then kill the controller server to stop Nav2 from resuming:
ros2 node kill /controller_server
```

**Resuming autonomous after manual:**
```bash
# If controller_server killed: restart it via bringup service or:
ros2 launch golf_cart_nav nav2_bringup.launch.py

# Re-send goal:
ros2 topic pub -1 /goal_pose geometry_msgs/PoseStamped ...
```

---

### 5.3 Re-establish initial pose after delocalization — quick steps

```
1. E-stop cart.
2. Drive or carry cart to nearest known landmark (§4.2 landmark table).
3. Orient cart to known heading (use compass app on phone if needed; ±5° is enough).
4. SSH in (or use on-board display if fitted):
   ros2 topic pub -1 /initialpose ... (landmark coords)
5. Watch particle cloud in RViz — wait for convergence (< 5 s normally).
6. If particles don't converge: call global localization service, keep cart still 10 s.
7. Resume autonomous goal.
```

---

### 5.4 Race-day 30-minute pre-run checklist (consolidated)

```
T-30 min  Power on cart. SSH in. Run §1.2 software check.
T-25 min  Confirm CAN up and ECU heartbeat received.
T-20 min  Set initial pose. Confirm particle cloud tight.
T-15 min  Run AEB test (wave hand at ultrasonic).
T-10 min  Drive one manual lap of course: note obstacles, surface, sun angle.
T-05 min  Load competition waypoints / action goal.
T-02 min  Operator picks up kill switch. Confirm transmitter battery: > 50%.
T-00 min  Release e-stop. Confirm Nav2 action accepted. Stand clear.
```

---

### 5.5 Minimum Viable Run (guarantee completion over score)

If multiple systems are failing, disable non-essential systems to complete the course:

| System | Safe to disable? | How |
|--------|-----------------|-----|
| Ultrasonic AEB (secondary) | YES if LiDAR AEB works | `ros2 param set /safety_node ultrasonic_enabled false` |
| Camera / vision pipeline | YES (if not scored) | Kill camera node: `ros2 node kill /camera_node` |
| GPS integration | YES if LiDAR localisation good | Remove GPS from EKF sensor list |
| Loop closure / SLAM | YES if static map loaded | Already off in localisation-only mode |
| Dynamic obstacle tracking | RISKY — only if course is empty | `ros2 param set /local_costmap obstacle_layer.enabled false` |
| CAN telemetry logging | YES | Kill logger node |

**Minimum working set:** KV260 + LiDAR + AMCL + Nav2 controller + CAN drive output + hardware e-stop. Everything else is optional for a scored run.

---

## §6 — Logistics Failures

### 6.1 Spare parts checklist

Carry to every competition:

```
[ ] SD card × 2 (second: pre-imaged, sealed in anti-static bag, tested 1 week prior)
[ ] USB-A to Micro-USB cable × 2 (LiDAR, UART console)
[ ] USB-C PD charger (for KV260) × 2
[ ] Ethernet cable Cat5e × 2 (1 m tether for operator laptop)
[ ] 12 V → 5 V buck converter (spare for logic power rail)
[ ] CAN termination resistors 120 Ω × 4
[ ] Spare USB CAN adapter (PEAK PCAN-USB or Kvaser Leaf) × 1
[ ] Servo horn screwdriver + spares
[ ] Battery charger + correct connector
[ ] Multimeter
[ ] Spare fuses (5 A, 10 A, 20 A — match your fuse block)
[ ] Zip ties × 20, electrical tape, velcro straps
[ ] Portable WiFi hotspot (if competition venue has no network)
[ ] Printed copy of this runbook (phone/laptop may be dead)
```

---

### 6.2 Firmware rollback procedure

**If new software broke something at competition, roll back to last known good:**

```bash
# Method A — Swap SD card to known-good image (fastest, < 2 min):
1. Power off KV260.
2. Swap to spare SD card (pre-imaged at home with known-good state).
3. Power on. Wait 90 s. SSH in. Verify.

# Method B — Git rollback if only software changed (not OS/firmware):
ssh ubuntu@192.168.X.X
cd ~/golf_cart_ws
git log --oneline -10              # find last known good commit
git checkout <GOOD_COMMIT_HASH>    # detached HEAD is fine for competition
colcon build --packages-select golf_cart_nav golf_cart_control
source install/setup.bash
sudo systemctl restart ros2_bringup

# Method C — Docker rollback (if using containers):
docker pull golf_cart_ros:stable   # pre-pushed "stable" tag
docker run --rm golf_cart_ros:stable ...
```

**Discipline:** tag a git commit and push a "stable" Docker image the night before every competition. Never compete on HEAD without this fallback.

---

### 6.3 10-minute emergency hardware fix procedures

**Loose/broken USB cable to LiDAR:**
```
Time: 1–2 min
1. Power off LiDAR (or the USB hub).
2. Swap cable.
3. Power on. Run §2.3 LiDAR check.
```

**CAN transceiver replaced:**
```
Time: 5–8 min
1. Power off cart (critical: CAN bus at 12 V; finger-safe but static-sensitive).
2. Desolder or unplug transceiver board.
3. Plug in spare (same type — MCP2551 or TJA1050).
4. Bring up CAN: sudo ip link set can0 type can bitrate 250000 && sudo ip link set can0 up
5. Verify with candump.
```

**SD card replacement (covered in §2.1):** < 2 min.

**Steering servo slipped on shaft:**
```
Time: 8–10 min
1. Loosen servo horn bolt.
2. Command steering to 0° (straight) via ROS2 or manually.
3. Re-mount horn at 0°.
4. Tighten bolt. Test manual sweep ±30°.
```

---

## §7 — External Reference: Known Competition Failure Patterns

### IGVC (Intelligent Ground Vehicle Competition) — historical failure patterns

From published team reports and forum discussions:

| Failure | Frequency | Root cause |
|---------|-----------|------------|
| Lane marking detection fails under shadow/dew | Very common | Threshold tuning done in lab lighting only |
| GPS/IMU divergence in turn | Common | No wheel odometry fusion; relied on GPS alone |
| E-stop required due to AEB non-trigger | Common | AEB tuned conservatively in lab; too tight in field |
| Software crash under sun heat (ARM SOC throttling) | Occasional | SOC thermal throttle at 80 °C → process killed |
| Delocalization entering GPS-denied underpass | Occasional | GPS dropout not handled; LiDAR not fused |

**KV260-specific:** Monitor SOC temperature during run. Xilinx/AMD Kria KV260 throttles the PL (FPGA fabric) at 85 °C and may OOM-kill processes at high load. At competition, ensure 1–2 m/s airflow across heatsink (small fan attached if outdoors in summer).

```bash
# Monitor SOC temp:
watch -n 2 cat /sys/class/thermal/thermal_zone0/temp   # divide by 1000 = °C
```

### Robomagellan — historical failure patterns

| Failure | Root cause |
|---------|-----------|
| Missed waypoint by 5+ m | GPS accuracy in tree cover; no LiDAR fallback |
| Robot circles waypoint forever | Reached goal radius not met; needed tolerance increase |
| Stuck on slight incline | Differential drive lost traction on dew-wet grass |
| Waypoint coordinate wrong | Manual data entry error; no sanity check on distance |

**Lessons applicable to golf cart:**
1. Always sanity-check waypoint distance against course map — a 10x coordinate error is easy to make.
2. Tune goal-reached tolerance on the actual grass surface, not simulator.
3. Have a traction test: accelerate from stop on the actual grass before the official run.

---

## Appendix A — Useful One-Liners (keep this printed)

```bash
# Full topic list with Hz:
ros2 topic list | xargs -I{} sh -c 'echo -n "{}: "; ros2 topic hz {} --window 5 2>&1 | tail -1'

# Check TF tree completeness:
ros2 run tf2_tools view_frames && evince frames.pdf

# Nav2 action status:
ros2 action list
ros2 action send_goal /navigate_to_pose nav2_msgs/action/NavigateToPose \
  '{pose: {header: {frame_id: "map"}, pose: {position: {x: 5.0, y: 0.0}}}}'

# Check CAN traffic live:
candump can0 | grep -v "^$"

# Restart only Nav2 lifecycle nodes without full bringup:
ros2 lifecycle set /amcl deactivate && ros2 lifecycle set /amcl activate

# AMCL covariance at a glance (trace of 2D position covariance):
ros2 topic echo /amcl_pose --once | grep -A2 covariance

# Battery voltage from CAN (adjust PGN to your ECU):
cansend can0 18EA0017#ECFF00 && candump can0 -n 3
```

---

## Appendix B — Competition-Day Emergency Contacts

```
Team lead:          _______________  _______________
Faculty advisor:    _______________  _______________
Competition marshal: _______________  _______________
Nearest hardware store: _______________
```

---

*Sources: Nav2 documentation (nav2.org), RPLidar SDK, KV260 Hardware User Guide UG1092,
SocketCAN kernel docs (kernel.org/doc/html/latest/networking/can.html),
IGVC competition archives (igvc.org), team post-mortems from IGVC 2019–2023,
Robomagellan competition rules and community forums (society of robots).*

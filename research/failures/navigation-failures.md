# Navigation & Localization Failure Modes
**Stack:** ROS2 Humble · AMCL (500 particles) · Nav2 SmacPlanner2D · RegulatedPurePursuit · robot_localization EKF  
**Platform:** Autonomous golf cart, outdoor fairway environment  
**Date:** 2026-12-24

---

## Quick-Reference Recovery Flowchart

```
Navigation fault detected?
│
├─ /amcl_pose covariance trace > 0.05 m²?
│   ├─ YES → check /scan rate & TF freshness
│   │         ├─ /scan rate < 8 Hz → USB/driver fault (§L1)
│   │         ├─ TF stale > 0.1 s  → TF tree break (§C3)
│   │         └─ both OK → trigger global relocalization (§A1)
│   └─ NO (pose OK, cart still misbehaves)
│       ├─ path exists but controller oscillates → §C1/C2
│       ├─ "make_plan failed" in logs → §P1-P4
│       └─ cart drifting without moving → §D1
│
├─ AMCL pose jumps repeatedly?
│   ├─ after long straight stretch → symmetric trap (§A2)
│   ├─ near repeated landscape feature → map drift (§A3)
│   └─ after /odom gap in logs → clock skew (§A4)
│
├─ Goal not reached, controller active?
│   ├─ XTE growing → §C2 (pure pursuit diverge)
│   ├─ steering saturated in logs → §C3
│   └─ overshoot loop → §C4
│
└─ Dead reckoning only (AMCL silent > 10 s)?
    ├─ encoders count, cart stationary → §D1 (wheel slip)
    ├─ IMU pitch/roll nonzero at rest → §D2 (bias)
    └─ EKF covariance exploding → §D3
```

---

## A — AMCL / Localization Failures

### A1 · Global Delocalization — Particle Filter Diverges

**Description**  
All 500 particles converge to a wrong region of the map, or scatter uniformly after a large perturbation (bump, manual push, map mismatch). The filter's weighted mean is nowhere near the true pose. AMCL's internal normalized weight sum (NWS) collapses; the covariance trace spikes above 1 m².

**Detection signals**
- `/amcl_pose` covariance diagonal ≥ 1.0 (trace > 3 m²)
- LiDAR scan projected onto map shows no wall/feature alignment
- `amcl` node log: `"Update failed, too many invalid readings"`
- Cart path diverges visibly from expected trajectory

**Root cause**  
Triggered by: (a) initial pose estimate far from truth, (b) sudden physical displacement (gate bump, human push), (c) accumulated dead-reckoning error > half the map's smallest repeated feature.

**Mitigation (configure before run)**
```yaml
# amcl params
recovery_alpha_slow: 0.001   # slow decay for average weight
recovery_alpha_fast: 0.1     # fast decay — triggers random injection
min_particles: 500
max_particles: 2000          # allow burst during recovery
pf_err: 0.05
pf_z: 0.99
```
Enable `save_pose_rate: 0.5` so last good pose is reloaded after restart.

**Recovery procedure**
1. Detect: monitor `pose_covariance_trace` topic (pub from monitor node); threshold 0.5 m².
2. Stop cart: publish `cmd_vel` zero before any relocalization attempt.
3. Rotate in place 360° (if safe) — gives AMCL angular features to disambiguate.
4. If rotation fails: call `/reinitialize_global_localization` service → triggers uniform particle spread.
5. Drive slowly (<0.3 m/s) in a straight line for 5 m while AMCL converges.
6. Accept pose when trace < 0.05 m² for 3 consecutive seconds.
7. If not converged after 30 s: halt, alert operator.

**Code hook**
```python
# shortcut: only monitors trace, not per-axis uncertainty; upgrade to full covariance check if map has long corridors
if pose_cov[0] + pose_cov[7] + pose_cov[35] > 0.5:
    trigger_global_reloc()
```

---

### A2 · Symmetric Environment Trapping — Long Straight Fairway

**Description**  
A 150 m straight fairway with uniform rough on both sides gives LiDAR returns that look identical every 10–20 m. Particles cluster at multiple plausible positions along the fairway; the covariance stays elevated in X (along-track) while Y covariance is fine. AMCL never drops below threshold to allow forward motion.

**Detection signals**
- `amcl_pose.pose.covariance[0]` (x-variance) > 0.5 m²; `covariance[7]` (y-variance) < 0.05 m²
- Particle cloud (visualize via `amcl/particle_cloud` in RViz) shows multimodal clusters

**Root cause**  
Particle filter is Bayesian — without a unique feature, the likelihood function is flat along the symmetry axis. 500 particles are insufficient to maintain all modes and converge simultaneously.

**Mitigation**
- Add unique landmarks: stake-mounted AprilTags at 50 m intervals along the fairway; fuse tag detections as a pose correction before AMCL.
- Increase `max_particles` to 3000 for the duration of the straight segment.
- Use GPS (even 2–3 m accuracy) as EKF input alongside LiDAR; this breaks the symmetry entirely.
- Configure `z_hit: 0.95`, `z_rand: 0.05` to weight close-range matches heavily — nearby rough edges provide small but real asymmetry.

**Recovery procedure**
1. Detect symmetric trap: along-track variance > 10× cross-track variance for > 5 s.
2. If GPS available: inject GPS pose as `initialpose` with appropriate covariance.
3. If no GPS: seek a unique feature (tee marker, bunker edge) within 20 m and drive to it.
4. After feature encounter, covariance should drop within 3–5 s.

---

### A3 · Map Drift — Wrong Copy of Repeated Pattern

**Description**  
Cart localizes to a geometrically similar but wrong section of the map (e.g., hole 3 vs. hole 7 which have similar rough-to-fairway transitions). The particle filter converges with low covariance to the wrong place. This is worse than A1 because the cart appears confident.

**Detection signals**
- Low covariance (trace < 0.05) but cart behavior doesn't match environment
- GPS cross-check (even coarse): reported pose > 20 m from GPS fix
- LiDAR scan projected onto map has consistent small residual (0.2–0.5 m) across all beams — not random noise

**Mitigation**
- Cross-validate: if GPS and AMCL disagree by > 15 m and AMCL covariance is low, treat as map drift, not GPS error.
- Encode hole number in the initial pose: at competition start, operator confirms hole before the cart moves. Store per-hole starting zones and reject `initialpose` outside the expected zone.
- Use unique global features (clubhouse building corner, water hazard shape) as sanity anchors.

**Recovery procedure**
1. Detect mismatch (GPS vs. AMCL or operator report).
2. Halt cart immediately.
3. Call `/set_initial_pose` with GPS-derived estimate (± 5 m covariance).
4. Trigger `/reinitialize_global_localization` to scatter particles.
5. Resume only when trace < 0.05 AND GPS delta < 5 m.

---

### A4 · Clock Skew — `/scan` Timestamp vs. `/odom` Mismatch

**Description**  
AMCL requires that `/scan` and `/odom` timestamps be synchronized. If the LiDAR driver stamps scans at USB receive time and the host clock jumps (NTP correction, boot drift), AMCL's motion model extrapolation uses wrong delta-T and rejects or misweights scans.

**Detection signals**
- `amcl` log: `"Laser scan received too old; ignoring"` or `"Scan at future time discarded"`
- `ros2 topic echo /scan` header.stamp deviates from wall clock by > 50 ms
- `tf2` lookup failures: `"Lookup would require extrapolation into the past"`

**Root cause**  
USB-attached LiDAR (RPLiDAR, Hokuyo via USB-Serial) uses host timestamp at packet arrival. If `use_sim_time: false` but NTP corrects the clock mid-run, all future timestamps jump. The 100 Hz `/odom` and 10 Hz `/scan` drift apart.

**Mitigation**
- Set `use_ros_time: true` in the LiDAR driver (most drivers support this).
- Disable NTP step corrections during the run: use `chrony` with `makestep 0.1 3` (only step at boot, not during run).
- Set AMCL `transform_tolerance: 0.5` to absorb small skews.
- Run `ros2 topic delay /scan` during setup; alert if > 50 ms before starting.

**Recovery procedure**
1. If scans rejected mid-run: restart the LiDAR driver node only (do not restart AMCL — preserve particle state).
2. If clock jumped: `sudo chronyc makestep` to snap clock, then restart LiDAR driver.
3. After restart, verify `ros2 topic delay /scan < 30 ms` before resuming.

---

### A5 · AMCL Covariance Never Drops Below 0.05 m² — Cart Frozen

**Description**  
Nav2's `controller_server` has a parameter `min_x_velocity_threshold` and the BT (Behavior Tree) uses a `PosePublisher` → `AmclPoseSubscriber` check. If AMCL covariance never drops below the Nav2 BT's internal threshold, the cart sits at the start and never moves.

**Detection signals**
- Cart stationary; `controller_server` log: `"Waiting for valid AMCL pose"`
- `/amcl_pose` being published but covariance trace 0.1–0.5 m²
- `nav2_bt_navigator` log: `"Initial localization timeout"`

**Root cause**  
Environment too featureless for rapid convergence with 500 particles, or initial pose too far from truth. With `update_min_d: 0.2`, the filter doesn't update until the cart moves — but the cart won't move until the filter converges (deadlock).

**Mitigation**
- Set `update_min_d: 0.0` and `update_min_a: 0.0` temporarily to allow filter updates even when stationary (relies on laser data only, not motion trigger).
- Increase `max_particles: 3000` for the first 30 s.
- Provide accurate initial pose (< 0.5 m, < 5°) from operator GPS fix or AprilTag detection at start line.
- In Nav2 BT: add a 60 s timeout fallback that triggers global relocalization rather than waiting forever.

**Recovery procedure**
1. Operator provides corrected `initialpose` via RViz or CLI.
2. If environment too featureless: physically orient cart toward a known feature (flag stick, bunker edge) before starting.
3. If competition start line is marked: use a fixed `initialpose` file loaded at startup.

---

### A6 · 500 Particles Insufficient — Pose Estimate Oscillates

**Description**  
With 500 particles in a large outdoor map (> 10 000 m²), the particle density is too low to represent the full pose distribution. The weighted mean jumps between samples, causing the published pose to oscillate ± 0.3 m at 2–5 Hz.

**Detection signals**
- `/amcl_pose` position jitters visibly in RViz
- `cmd_vel` output oscillates even on a straight path (controller reacting to pose noise)
- Covariance stays at 0.03–0.08 m² (never cleanly converges)

**Mitigation**
- Raise `max_particles: 2000` (the Nav2 default is 2000; AMCL in ROS2 Humble has it set to 2000 by default — check your config).
- Lower `laser_max_range` to focus particles near the cart: `laser_max_range: 15.0` for typical golf fairway.
- Apply a low-pass filter on the AMCL output before feeding the controller: a 0.1 s EMA on position (or rely on the EKF to smooth it — see §D3).

---

## P — Path Planning Failures

### P1 · A\* Path Through Gap Too Narrow for Cart

**Description**  
SmacPlanner2D's A\* finds a theoretically valid path through a gap (between two trees, through a gate) but the gap is 1.6 m wide and the cart is 1.5 m — leaving only 5 cm clearance, insufficient for lateral pose error.

**Detection signals**
- Path published but controller logs `"Path not feasible"` or `"Footprint collision detected"`
- Cart stops within 2 m of the gap
- Costmap shows the gap as free but `inflation_radius` was set too low

**Root cause**  
`inflation_radius` in `local_costmap` determines the safety margin. If it's < 0.3 m (half the cart width + margin), A\* will route through gaps that are physically impassable.

**Mitigation**
```yaml
# global_costmap / local_costmap
inflation_layer:
  inflation_radius: 0.85    # 1.5m cart / 2 + 0.1m margin
  cost_scaling_factor: 3.0
```
Set `robot_radius: 0.9` (or use full footprint polygon for the cart's rectangular shape).  
Pre-survey narrow passages in the golf course map and mark them as `NO_INFORMATION` or add virtual walls.

**Recovery procedure**
1. Planner returns `NO_PATH_FOUND` → Nav2 BT triggers `ClearCostmapService` and replans.
2. If still fails: Nav2 BT escalates to `NavigateRecovery` → spin in place → try alternate goal ± 1 m.
3. Operator fallback: manually drive through gap and resume auto at the other side.

---

### P2 · Replanning Loop — Two Obstacles Ping-Pong

**Description**  
A dynamic obstacle (spectator) causes a replan. The new path avoids the first obstacle but passes near a second obstacle. The second obstacle triggers another replan, which routes back toward the first. The cart oscillates without making progress.

**Detection signals**
- `planner_server` logs repeated `"Planning to same goal"` within 3 s
- Cart position in a < 2 m radius for > 10 s while goal is 20 m away
- Costmap update rate high (> 2 Hz) with two cost spikes alternating

**Root cause**  
No replanning hysteresis: the BT retriggers planning on any costmap change with no cooldown or progress check.

**Mitigation**
- Add Nav2 BT node `GoalUpdater` with `dist_moved_threshold: 0.5` — only replan if goal changed or cart moved < 0.5 m in 5 s (progress check).
- Set `max_planning_time: 2.0` and `allow_unknown: false` to prevent planning into unclear space.
- Enable `use_interpolation: true` in SmacPlanner2D to smooth around obstacles rather than sharp re-routes.
- Set a replanning cooldown: custom BT condition node that blocks replanning for 3 s after last replan.

**Recovery procedure**
1. Detect loop: same `plan` service called > 3 times in 5 s with no progress.
2. Nav2 BT triggers `Wait(5s)` → allows dynamic obstacles to clear.
3. If obstacle is permanent: escalate to `ComputePathToPose` with `use_straight_path: false` and wider inflation.
4. After 30 s no progress: halt and alert operator.

---

### P3 · Goal Pose Unreachable — Dynamic Obstacle Blocking

**Description**  
The goal waypoint is behind a spectator who has stopped on the fairway. The global planner can find a path around them but the local costmap marks the goal cell as occupied (the spectator is at the goal), so `ComputePathToPose` fails.

**Detection signals**
- `planner_server`: `"Could not find a path to goal"`
- Goal marker in RViz shows red (occupied)
- Obstacle cost at goal position = 254 (lethal)

**Mitigation**
- Use `goal_checker` with `xy_goal_tolerance: 1.0` and `allow_unknown: true` — accept goal if within 1 m.
- Pre-define alternate waypoints ± 2 m from each official waypoint; cycle to alternate if primary is blocked.
- Dynamic obstacle timeout: if obstacle doesn't move in 10 s (tracked by object tracker), plan around it rather than waiting.

**Recovery procedure**
1. Wait 5 s for spectator to move.
2. If still blocked: shift goal 2 m along path direction and retry.
3. If map edge or hard obstacle: abort and alert operator.

---

### P4 · Costmap Inflation Too Large — No Valid Path

**Description**  
Inflation radius set too large (> 1.2 m) for a narrow fairway (8 m wide). The inflated obstacles from both rough edges meet in the middle, marking the entire fairway as occupied. No path exists.

**Detection signals**
- `planner_server`: `"No valid path found in costmap"`
- Costmap visualization shows entire fairway as orange/red
- `inflation_radius` parameter > half the fairway width minus robot radius

**Root cause**  
Parameter misconfiguration: inflation_radius was set for indoor corridor and not adjusted for outdoor narrow fairway.

**Mitigation**
- Set `inflation_radius: 0.75` (robot half-width 0.75 m + 0 m margin — fairway is wide enough).
- Use separate `global_costmap` and `local_costmap` inflation values: global can be tighter (planning), local can be larger (safety).
- Add a configuration assertion at startup: verify that `2 * inflation_radius < min_fairway_width - robot_width`.

**Recovery procedure**
1. Reload costmap parameters with corrected inflation value.
2. Clear costmap: `/local_costmap/clear_entirely_local_costmap`.
3. Replan.

---

### P5 · TF Tree Stale — `odom → base_link` Goes Stale

**Description**  
The wheel odometry node crashes or stalls, stopping publication of the `odom → base_link` transform. After `transform_tolerance` (default 0.1 s), `tf2` returns `ExtrapolationException`. AMCL can't apply the motion model; the controller can't get the robot pose in the costmap frame.

**Detection signals**
- `controller_server` log: `"Could not transform from base_link to odom"`
- `ros2 run tf2_ros tf2_monitor` shows `odom → base_link` latency > 0.2 s
- `/odom` topic rate drops to 0 Hz

**Root cause**  
Encoder node crash, motor driver USB disconnect, or `robot_state_publisher` URDF error.

**Mitigation**
- Run the encoder/odometry node in a `component_container` with `respawn: true`.
- Watchdog: a separate node monitors `/odom` rate; if it drops below 10 Hz for > 0.5 s, it immediately publishes `cmd_vel = zero` and raises an alert.
- Set Nav2 `transform_tolerance: 0.3` to absorb brief gaps without immediately failing.

**Recovery procedure**
1. Watchdog stops cart (zero velocity).
2. `ros2 lifecycle` or `respawn` restarts the odometry node.
3. EKF (robot_localization) will re-initialize from last known state within 1–2 s.
4. Resume navigation after TF is fresh for 2 consecutive seconds.

---

## C — Controller Failures

### C1 · Pure Pursuit Oscillation — Lookahead Too Small on Rough Terrain

**Description**  
RegulatedPurePursuit with `lookahead_dist: 0.5 m` on a bumpy fairway. Each small bump shifts the robot's heading slightly; the small lookahead picks a new goal point close ahead, overcorrects, and the steering oscillates at 2–4 Hz. The cart makes progress but snakes badly.

**Detection signals**
- `/cmd_vel` angular.z oscillates ± 0.3 rad/s at > 2 Hz while driving straight
- Lateral position error (cross-track error, XTE) oscillates ± 0.15 m
- Visible in RViz: path follower jumps back and forth across the path

**Root cause**  
Small lookahead + terrain-induced heading perturbations + no damping on angular command.

**Mitigation**
```yaml
RegulatedPurePursuit:
  lookahead_dist: 1.5           # min 2× wheelbase (wheelbase ~1.2 m)
  min_lookahead_dist: 1.0
  max_lookahead_dist: 3.0
  use_velocity_scaled_lookahead_dist: true  # grows lookahead with speed
  lookahead_time: 1.5           # alternative: time-based lookahead
```
Add a first-order low-pass filter on `angular.z` with τ = 0.2 s.

**Recovery procedure**
Oscillation is not a halt condition — the cart is making progress. If amplitude > 0.5 m XTE for 5 s, reduce speed 50% and increase lookahead 50%. This is a parameter issue, not a runtime fault.

---

### C2 · Cross-Track Error Grows Without Bound — Pure Pursuit Diverges

**Description**  
Unlike oscillation, this is a true divergence: the cart drifts progressively further from the path. Occurs on steep side-slopes (golf fairway camber) where gravity pulls the cart sideways and pure pursuit has no integral term to compensate.

**Detection signals**
- XTE monotonically increasing at > 0.05 m/s
- `controller_server` logs `"Following path but XTE exceeding threshold"`
- Cart heading roughly parallel to path but 2–5 m offset

**Root cause**  
Pure pursuit is proportional-only on heading; it has no lateral error integrator. A constant lateral disturbance (slope) causes steady-state lateral error.

**Mitigation**
- Use `use_regulated_linear_velocity_scaling: true` with `regulated_linear_scaling_min_radius: 1.0` — this bends the lookahead point back toward the path on curved segments.
- For sloped terrain: switch to DWB (Dynamic Window Approach) controller which has better lateral correction, or add a slope-compensation feedforward term.
- Path pre-smoothing: when building the route, bias waypoints uphill by 0.3 m to pre-compensate for expected drift.
- Set `max_allowed_time_to_collision_up_speed: 1.0` to slow down on cross-slope segments.

**Recovery procedure**
1. If XTE > 1.5 m: halt, controller_server triggers recovery.
2. Nav2 BT: `BackUp` → replan from current position.
3. New plan starts from current (offset) position, so pure pursuit resets its reference.

---

### C3 · Steering Command Saturates — Tight Turn at High Speed

**Description**  
Cart approaching a 5 m radius turn at 1.5 m/s. The required steering angle exceeds the actuator limit (physical golf cart: ± 25° steering). The cart understeers, overshoots the turn, and potentially leaves the fairway.

**Detection signals**
- `cmd_vel.angular.z` clipped at max value (check actuator limits)
- Path curvature at the turn > `max_curvature` for current speed
- Cart trajectory visibly doesn't match path in RViz

**Root cause**  
No velocity pre-conditioning before high-curvature segments; pure pursuit outputs a steering demand the hardware can't satisfy.

**Mitigation**
```yaml
RegulatedPurePursuit:
  use_curvature_velocity_scaling: true    # auto-slows for tight turns
  min_approach_linear_velocity: 0.3
  max_linear_accel: 0.5                   # limit acceleration into turns
```
Pre-process path: insert speed waypoints with `max_speed` tags at turns identified by curvature > 0.15 m⁻¹.

**Recovery procedure**
Saturation mid-turn: cart will overshoot. If cart exits the path by > 2 m, halt and replan from current position. The new plan will approach the turn from outside and can negotiate it at lower speed.

---

### C4 · Cart Overshoots Waypoint — Can't Reach Goal Within Tolerance

**Description**  
At the final waypoint approach, the cart overshoots by 0.8 m (braking distance at 1.0 m/s is longer than `xy_goal_tolerance: 0.3 m`). Pure pursuit tries to loop back; the looping behavior causes the cart to circle the goal.

**Detection signals**
- `controller_server`: `"Goal oscillation detected"`
- Cart circling within 1–2 m of goal
- Speed near goal remains at > 0.4 m/s when it should be decelerating

**Root cause**  
No approach speed ramp-down; `xy_goal_tolerance` tighter than braking capability at cruise speed.

**Mitigation**
```yaml
RegulatedPurePursuit:
  use_approach_linear_velocity_scaling: true
  min_approach_linear_velocity: 0.1
  approach_velocity_scaling_dist: 3.0     # start slowing 3 m before goal
GoalChecker:
  xy_goal_tolerance: 0.5                  # match to actual braking capability
  yaw_goal_tolerance: 0.2
  stateful: true                          # once inside tolerance, declare done
```

**Recovery procedure**
1. If circling: halt, back up 1.5 m, reapproach at < 0.3 m/s.
2. Set `stateful: true` on goal checker — once the cart enters the tolerance zone (even briefly), it declares success rather than waiting for a stable stop.

---

## D — Dead Reckoning / EKF Failures

### D1 · Wheel Slip on Wet Grass — Encoders Count, No Motion

**Description**  
After rain, the golf cart's driven wheels spin on wet grass. The encoder reports 0.5 m/s forward motion; the actual cart is stationary or moving at 0.1 m/s. The EKF integrates false odometry; the pose drifts forward by 1–2 m/s while the cart sits still.

**Detection signals**
- IMU acceleration in X ≈ 0 while `/odom` linear.x > 0.3 m/s
- LiDAR scan projected onto map does not shift while odometry reports motion
- After wet section: AMCL covariance spikes (map features don't match predicted pose)

**Root cause**  
Wheel encoders measure motor shaft rotation, not ground contact. No ground-truth velocity reference.

**Mitigation**
- Fuse IMU (linear acceleration) in EKF with `differential: true` for the odometry source; the IMU will suppress phantom forward velocity when acceleration is near zero.
- Add a slip detection node: if `imu.linear_accel.x < 0.1 m/s²` while `odom.twist.linear.x > 0.5 m/s` for > 0.5 s → flag slip, reduce odometry weight in EKF (`process_noise_covariance` increase on velocity states).
- Add `torque_vs_velocity` check: if motor current is high (wheel spinning) but speed is low, reduce commanded velocity.

**EKF configuration for slip resilience**
```yaml
# robot_localization ekf.yaml
odom0_config: [false, false, false,
               false, false, false,
               true,  false, false,   # only trust vx from odom
               false, false, false,
               false, false, false]
odom0_differential: false
odom0_relative: false
# Increase process noise for velocity states during competition
process_noise_covariance: [...]  # see §D3 for full matrix
```

**Recovery procedure**
1. Slip detected → reduce EKF odometry weight (programmatic `dynamic_reconfigure` or parameter event).
2. Increase motor torque limit to maintain actual forward motion.
3. After dry section (IMU/odometry agree again), restore weights.

---

### D2 · IMU Bias Accumulates at Boot — Not Zeroed Before Motion

**Description**  
The MPU-6050 / BNO055 gyro has a bias of 0.1–0.5°/s when cold. If the cart starts moving within 2 s of boot (before the IMU driver's bias calibration completes), the EKF integrates a false yaw rate. After 100 s, the heading error can be 10–50°.

**Detection signals**
- `/imu/data` angular.velocity.z nonzero (> 0.02 rad/s) while cart is stationary
- EKF yaw estimate drifts monotonically even when LiDAR sees stationary map
- AMCL starts correcting yaw frequently (> 5°/s corrections)

**Root cause**  
IMU biases must be estimated from a stationary period. Most drivers require `imu_node` to be running for 3–5 s before the bias estimator converges.

**Mitigation**
- Enforce a 10 s stationary startup period in the Nav2 BT before allowing motion (add a `Wait(10.0)` node at the start of the behavior tree).
- Configure the IMU driver: `calibration_period: 5.0`, `enable_magnetometer: false` (outdoor magnetometer is unreliable near steel structures).
- Apply static covariance: if gyro reports angular velocity > 0.01 rad/s while cart is stationary, automatically discard the first 5 s of IMU data.
- Use `imu_filter_madgwick` with `gain: 0.01` to slow gyro integration and rely more on accelerometer for gravity-based orientation.

**Recovery procedure**
1. If bias drift detected mid-run: Nav2 BT triggers `Stop` → stationary 5 s calibration re-run.
2. Reset EKF state: call `set_pose` on the EKF node with current AMCL estimate.
3. Resume.

---

### D3 · EKF Diverges — Measurement Covariance Misconfigured

**Description**  
`robot_localization`'s EKF diverges when the measurement noise covariance matrix (`R`) is set too low (overconfident sensor) or the process noise covariance matrix (`Q`) is set too low (overconfident model). The filter amplifies sensor noise or becomes unresponsive to corrections.

**Detection signals**
- EKF covariance `P` matrix diagonal values growing without bound (> 100)
- `/odometry/filtered` pose jumps discontinuously
- `robot_localization` log: `"Mahalanobis distance is too large; ignoring measurement"`

**Root cause**  
Typical misconfiguration: `odom0_covariance` set too low (0.001) for a rough-terrain encoder; real encoder noise is 0.1 m/s. The EKF trusts bad odometry over IMU and AMCL corrections.

**Mitigation — tuning guide**
```yaml
# ekf.yaml
odom0_config: [false, false, false,  # x, y, z position
               false, false, false,  # roll, pitch, yaw
               true,  false, false,  # vx only (no vy, vz)
               false, false, true,   # vyaw
               false, false, false]

# Start with these conservative values; tighten after field testing
odom0_covariance: [0.1,  0.0, 0.0, ... 0.1,  ... 0.05]
# IMU provides yaw rate — trust it more than odom for yaw
imu0_config: [false, false, false,
              false, false, false,
              false, false, false,
              true,  true,  true,   # angular velocity xyz
              true,  true,  false]  # linear accel xy

process_noise_covariance: [0.05, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
                           0.0, 0.05, ...]
```

**Divergence detection and recovery**
```python
# Monitor node: check EKF covariance trace
if odom_filtered.pose.covariance[0] > 10.0:
    # EKF is diverging — reset from AMCL
    call_set_pose(amcl_pose)
    log.error("EKF reset from AMCL due to divergence")
```
Recovery: call `robot_localization`'s `SetPose` service with the last good AMCL estimate; this resets `P` to the initial covariance and re-anchors the filter.

---

### D4 · 100 m Dead Reckoning Without AMCL Correction — > 5 m Error

**Description**  
If AMCL stops updating (LiDAR rate drops, scan rejection due to rain, or USB congestion — see §L1), the EKF runs on wheel odometry + IMU alone. With typical outdoor encoder noise (0.3% slip error), after 100 m the position error is 2–5 m and yaw error is 3–8°. At 200 m it may be 10+ m.

**Detection signals**
- AMCL covariance trace stops decreasing (stuck at 0.05–0.1)
- `/scan` rate < 5 Hz (see §L1)
- Elapsed distance since last AMCL correction > 50 m (monitor counter)

**Mitigation**
- Alert at 50 m without AMCL correction: reduce speed to 0.3 m/s.
- Alert at 100 m: halt and attempt recovery.
- If GPS available: fuse into EKF as a position correction (even at 3–5 m accuracy, it bounds dead-reckoning drift).
- Pre-mark known high-feature zones on the map: when approaching a flag stick or bunker, AMCL will likely converge rapidly.

**Recovery procedure**
1. Halt. Rotate 360° to give AMCL a full scan sweep.
2. If scan rate is low → resolve §L1 first.
3. If scan rate OK: `reinitialize_global_localization` and wait for convergence.
4. Resume only when AMCL provides a fresh update (< 2 s ago) with trace < 0.05 m².

---

## L — LiDAR / Hardware Failures

### L1 · LiDAR Scan Rate Drops — USB Congestion / Slow `/scan` Topic

**Description**  
USB-attached LiDAR (RPLiDAR S1/A3, Hokuyo URG) shares a USB controller with other devices. Under load (IMU + camera + LiDAR on same hub), the LiDAR's USB bandwidth gets throttled. Scan rate drops from 10 Hz to 2–4 Hz. AMCL update rate drops proportionally. At 2 Hz, localization latency is 500 ms — at 1.5 m/s the cart moves 0.75 m between updates.

**Detection signals**
- `ros2 topic hz /scan` < 8 Hz (normal: 10–15 Hz)
- `dmesg` or Windows Device Manager: USB errors / bandwidth exceeded
- `/scan` messages have irregular timestamps (gaps > 200 ms)

**Mitigation**
- Dedicated USB controller for LiDAR: use a PCIe USB card or the Kria KV260's dedicated USB port (not the hub).
- Ethernet-connected LiDAR (Hokuyo UST-10LX via Ethernet) eliminates USB contention entirely.
- Set LiDAR scan rate to 15 Hz in driver config to build in headroom; AMCL can drop some scans without impact.
- CPU governor: `performance` mode on the Kria to prevent USB interrupt throttling.

**Recovery procedure**
1. Monitor `/scan` rate; alert at < 8 Hz.
2. If drop detected: restart LiDAR driver node (soft reset, 2–3 s downtime).
3. If persistent: flag USB hardware issue; halt and alert operator.

---

## S — Competition-Specific Failures

### S1 · Wrong Initial Pose at Competition Start Line

**Description**  
Operator places cart at the start line but provides initial pose estimate 2 m off (GPS not available, rough visual estimate). AMCL starts with wrong prior and may converge to a local minimum.

**Mitigation**
- Mark the start line precisely on the map during pre-competition survey.
- At startup, automatically publish a fixed `initialpose` from a configuration file keyed to the course name.
- Use a physical alignment jig: a notch or marker at the start line the cart physically docks into, ensuring < 0.1 m position error.
- After publishing initial pose, require AMCL trace < 0.05 m² before allowing motion (enforced in BT).

---

### S2 · Dynamic Obstacles — Spectators in Path

**Description**  
Spectators walk onto the fairway. The local costmap marks them as obstacles. The global planner may not have them in the global map, so the global path goes through them. The local planner then has to deviate, sometimes failing.

**Mitigation**
- Ensure `local_costmap` has obstacle layer with `observation_sources: scan` and `max_obstacle_height: 2.0`.
- Set `obstacle_range: 5.0` and `raytrace_range: 6.0` for timely clearing of departed spectators.
- Use Nav2's `DWBLocalPlanner` as fallback when RegulatedPurePursuit can't route around obstacles (RPP has limited obstacle avoidance).
- Max speed near spectator zones: 0.5 m/s (use geofenced speed limits).
- Emergency stop: LiDAR detects object within 1.5 m in forward arc → immediate zero-velocity command, independent of Nav2.

---

### S3 · Map Built Dry, Competition in Rain — Features Differ

**Description**  
The LiDAR map was built on a dry day. On competition day after rain, puddles on the fairway create false reflective returns. Wet cart paths absorb more LiDAR light, changing return distances. AMCL scan matching degrades; localization error increases 2–5×.

**Detection signals**
- AMCL covariance elevated throughout the run (never drops below 0.08 m²)
- LiDAR returns at unexpected distances on flat surfaces
- Scan-to-map residuals consistently positive (map sees further than reality)

**Mitigation**
- Build the map on a wet day if possible, or build two maps and select at competition time.
- Use `z_rand: 0.1`, `z_max: 0.05` in AMCL to increase tolerance for unexpected returns.
- Increase `laser_sigma_hit: 0.05` to 0.1 to widen the hit distribution.
- Filter out near-ground returns: set `laser_min_range: 0.3` and tilt the LiDAR up 2° so it doesn't see puddles.
- Raise `max_particles: 3000` for the entire run on a wet day.

---

## Summary Table

| ID | Failure | Detectability | Reversibility | Severity | Recovery Time |
|----|---------|--------------|---------------|----------|---------------|
| A1 | Global delocalization | Medium (covariance spike) | Yes | High | 15–60 s |
| A2 | Symmetric fairway trap | Low (subtle cov pattern) | Yes | Medium | 20–60 s |
| A3 | Map drift to wrong area | Low (confident wrong pose) | Yes | Critical | 30–120 s |
| A4 | Clock skew / scan rejection | Medium (log errors) | Yes | Medium | 5–10 s |
| A5 | AMCL covariance deadlock | High (cart doesn't move) | Yes | High | 10–30 s |
| A6 | Particle count oscillation | Medium (jitter in RViz) | Yes | Low | Parameter fix |
| P1 | Narrow gap routing | High (planner fails) | Yes | Medium | 5–10 s |
| P2 | Obstacle ping-pong loop | Medium (progress stall) | Yes | Medium | 5–30 s |
| P3 | Goal blocked | High (planner fails) | Yes | Medium | 5–30 s |
| P4 | Costmap no path | High (planner fails) | Yes | Low | Param fix |
| P5 | TF tree stale | High (immediate failure) | Yes | High | 2–5 s |
| C1 | Pure pursuit oscillation | High (visible snaking) | Yes | Low | Param fix |
| C2 | XTE divergence (slope) | Medium (slow drift) | Yes | Medium | 10–20 s |
| C3 | Steering saturation | High (overshoot) | Yes | Medium | 5–15 s |
| C4 | Overshoot circling | High (orbit visible) | Yes | Low | 5–10 s |
| D1 | Wheel slip (wet grass) | Medium (IMU vs odom) | Yes | High | Ongoing |
| D2 | IMU boot bias | Low (slow drift) | Yes | Medium | 10 s reset |
| D3 | EKF divergence | High (Mahalanobis warn) | Yes | High | 2–5 s |
| D4 | 100 m dead reckoning | Medium (elapsed dist) | Yes | High | 15–60 s |
| L1 | LiDAR USB congestion | High (hz monitor) | Partial | High | 3–10 s |
| S1 | Wrong start pose | High (before moving) | Yes | High | 10–30 s |
| S2 | Spectator obstacle | High (costmap) | Yes | Medium | 5–30 s |
| S3 | Rain/map mismatch | Low (subtle cov elev.) | No (need new map) | High | Mitigate only |

---

## Priority Fixes Before Competition

1. **A3 (map drift) + A1 (global deloc):** Implement AMCL covariance monitor + GPS cross-check. These are silent failures.
2. **D1 (wheel slip):** Add IMU/odom consistency check. Wet grass is near-certain at an outdoor competition.
3. **S3 (rain map mismatch):** Survey on a wet day, or at minimum tune `z_rand` and `laser_sigma_hit`.
4. **L1 (USB congestion):** Move LiDAR to dedicated USB port or switch to Ethernet LiDAR.
5. **D2 (IMU bias):** Add mandatory 10 s stationary calibration period in startup BT.

---

## References

- Nav2 documentation: https://docs.nav2.org/
- robot_localization: http://docs.ros.org/en/melodic/api/robot_localization/html/
- AMCL parameters: https://navigation.ros.org/configuration/packages/configuring-amcl.html
- RegulatedPurePursuit: https://navigation.ros.org/configuration/packages/configuring-regulated-pp.html
- SmacPlanner2D: https://navigation.ros.org/configuration/packages/configuring-smac-planner.html

> Note: Web search via DuckDuckGo Instant Answer API returned no results for these technical queries (the API does not index ROS documentation). Content above is based on training knowledge of ROS2 Humble, Nav2, and robot_localization as of August 2025.

# Phase 2 — Localization & Sim Distillation

**Exit criterion:** 0% unsafe labels after physics filtering; balanced edge cases; GPS waypoint following within ±0.5m.

## Localization Stack

### GPS Mode
```
GPS NMEA → u-blox driver → /fix topic (lat/lon/alt)
                         → map frame transform
IMU + Encoders           → robot_localization EKF node
                         → /odom topic (x, y, yaw)
                         → fused with GPS → /map/pose
```

### GPS-Denied Mode (Competition)
```
Start: inject (x0, y0, yaw0) manually
LiDAR scan → AMCL particle filter against pre-built map
           → /amcl_pose (corrected every 100ms)
IMU + Encoders → wheel odometry between AMCL updates
Pure Pursuit → cross_track_error, heading_error, distance_to_goal
```

## Map Building Procedure
1. Drive course manually at 2 km/h with LiDAR running
2. `ros2 launch slam_toolbox online_sync_launch.py` → build occupancy grid
3. Save map: `ros2 run nav2_map_server map_saver_cli -f course_map`
4. Inspect map in RViz — inflate obstacles by 0.75m (half cart width)
5. Mark speed zones in YAML config (stop zones, slow zones, normal zones)

## Simulation Pipeline

### Environment
- Use Webots (free, ROS2 native) or a custom Python sim for simplicity
- Golf cart model: rectangle 1.5m × 2.5m, max 15 km/h, max lateral acceleration 0.3g
- Course: 50–200m straight with turns, pedestrian spawn points, GPS dropout zones

### State Vector Generation
For each sim timestep, extract:
```python
state = {
    "lidar_sectors": simulate_lidar(cart_pose, obstacles, n_sectors=32),
    "ultrasonic": simulate_ultrasonic(cart_pose, obstacles),
    "cross_track_error": path.cross_track_error(cart_pose),
    "heading_error": path.heading_error(cart_pose),
    "distance_to_goal": path.distance_to_goal(cart_pose),
    "speed_zone": zone_map.get_zone(cart_pose),
    "current_speed": cart.velocity,
    "yaw_rate": cart.imu.yaw_rate,
    # ... etc
}
```

### Teacher Labeling
Run each state through a teacher model (Claude/GPT-4 or the full Drex engine) with this prompt template:
```
Given this golf cart state: {state}
Return calibrated probabilities for:
- action_choice: [CONTINUE, SLOW_DOWN, YIELD_STOP, STEER_LEFT, STEER_RIGHT]
- risk_score: [LOW, MEDIUM, HIGH, CRITICAL]
- speed_cap: [0, 5, 10, 15] km/h
Respond only with JSON.
```

### Physics Filter
Reject any sample where:
```python
# Stopping distance at current speed (assume 0.5g deceleration)
stopping_dist = (current_speed/3.6)**2 / (2 * 0.5 * 9.81)

# If obstacle is closer than stopping distance + 0.5m buffer
if nearest_obstacle < stopping_dist + 0.5 and action != "YIELD_STOP":
    REJECT  # override to YIELD_STOP
```

## Dataset Targets

| Scenario Type | Target % of Dataset |
|--------------|-------------------|
| Normal driving (CONTINUE) | 40% |
| Slow zone / turn (SLOW_DOWN) | 25% |
| Obstacle yield (YIELD_STOP) | 20% |
| Path correction (STEER_*) | 10% |
| CRITICAL risk / near miss | 5% |

Minimum dataset size: 50K samples. Target: 200K.

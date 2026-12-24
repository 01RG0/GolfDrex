# Phase 5 — Field Trials

**Exit criterion:** Smooth lane tracking, clean obstacle yields, GPS-loss fallback confirmed.

## Pre-Trial Checklist (Every Session)

- [ ] E-stop button tested at 5 km/h before each session
- [ ] AEB threshold confirmed (place cone at 0.5m, trigger AEB manually)
- [ ] Black-box logger running (`rosbag2 record -a`)
- [ ] Safety driver briefed: hand on E-stop button during all autonomous runs
- [ ] Battery fully charged; low-voltage cutoff threshold verified
- [ ] Spare compute (pre-flashed Pi/MCU) in cart
- [ ] Course clear of non-participating pedestrians
- [ ] Camera lens clean; LiDAR spin confirmed

## Trial Sequence

### Session 1 — Creep Test (2 km/h)
- Autonomous mode at 2 km/h only
- Safety driver ready to intervene
- Goal: verify CAN commands reach ECU correctly, steering responds, AEB fires as expected
- Log: 10 laps minimum

### Session 2 — Slow Speed (5 km/h)
- Increase to 5 km/h
- Test pedestrian yield: walk across cart path at 10m → cart should SLOW_DOWN or YIELD_STOP
- Test: manual override mid-run (press brake pedal → cart should hand back to driver immediately)
- Log: 10 laps minimum

### Session 3 — Normal Speed (10 km/h)
- Increase to 10 km/h
- Run full course segment
- Test GPS-denied mode: unplug GPS mid-run → verify SLAM takes over, cart continues
- Log: 20 laps minimum

### Session 4 — Full Speed + Edge Cases (15 km/h)
- Maximum speed
- Inject edge cases:
  - Stationary obstacle in path (cone): expect YIELD_STOP at ≥ 3m
  - Narrow lane section: expect SLOW_DOWN + STEER corrections
  - Cross-wind / uneven terrain: watch for oscillation in steering
- Log: 30 laps minimum

### Session 5 — GPS-Denied Competition Simulation
- Remove GPS module before run
- Cart navigates using SLAM only
- Same course as GPS mode
- Measure position error at goal
- Repeat 5 times

## Black-Box Log Review Protocol

After each session, review `rosbag2` logs:
```bash
# Check for unexpected CRITICAL risk events
ros2 bag play session.db3 --topics /golfdex/risk_score | grep CRITICAL

# Check for AEB overrides
ros2 bag play session.db3 --topics /safety/aeb_override | grep ACTIVE

# Check cross-track error over session
ros2 bag play session.db3 --topics /path/cross_track_error
# Target: 95th percentile < 0.5m at 10 km/h
```

## Retraining Loop

After sessions 1–3, mix real cart data into training set:
```
Real cart manual logs (state vectors) → 
  teacher re-labels them → 
  physics filter → 
  add to dataset (target: 10–20% real data) →
  retrain GolfDrex → 
  deploy updated model
```

This closes the simulation-to-real gap and improves robustness to actual sensor noise.

## Competition Readiness Gate

Must pass ALL before competition:
1. ≥ 10 consecutive laps without manual intervention
2. 5/5 pedestrian yield tests passed
3. GPS-denied: position error < 2m over 200m
4. E-stop confirmed working at max speed
5. No CRITICAL events unresolved in black-box logs
6. Spare hardware tested and ready

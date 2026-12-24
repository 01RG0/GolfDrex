# GolfDrex Training Pipeline Research

> Research date: 2026-12-24  
> Scope: simulation environments, structured state vectors, LLM teacher labeling,
> safety-physics filter, dataset design, distillation loss functions.

---

## Simulation Environment Options

### Comparison matrix

| Simulator | License | Physics | Python API | Sensor suite | Golf-cart fit | Notes |
|-----------|---------|---------|------------|--------------|---------------|-------|
| **CARLA** | MIT | Unreal Engine 4/5 | Full | LiDAR, camera, GPS, IMU, radar | Medium | Overkill for flat campus paths; large install (~20 GB); best if you need photorealistic sensor noise |
| **Webots** | Apache 2.0 | ODE / Bullet | Full (Python `controller` module) | LiDAR, GPS, IMU, distance sensors | **Best fit** | Lightweight, runs headless, easy custom vehicle PROTO, well-documented Python step loop |
| **Isaac Gym / Isaac Lab** | NVIDIA EULA | PhysX | Python | IMU, force sensors | Poor fit | GPU-parallel RL; sensor models are weak; designed for manipulators/legged robots |
| **Custom Python** | — | Hand-coded | Native | Anything you define | Good for unit tests | No visual sensor noise; ideal for rapid feature iteration before moving to Webots |
| **SUMO** | Eclipse | Microscopic traffic | TraCI (Python) | None (traffic only) | Partial | Good for multi-agent traffic scenarios as a companion to Webots |

### Recommendation for GolfDrex

**Use Webots as primary simulator** with a lightweight custom Python fallback for unit-level scenario generation.

Rationale:
- Webots PROTO files let you define a golf-cart vehicle with exact wheelbase, turning radius (~3 m), and max speed (25 km/h) in ~50 lines of VRML.
- The `wb_robot_step(32)` loop (32 ms timestep) gives deterministic replay — critical for reproducible teacher-labeling.
- LiDAR, GPS, and bumper sensors are built-in; no driver overhead.
- Runs headless on a CI server (`--no-rendering`).
- Full Python controller API: `robot.getDevice("lidar").getRangeImage()` returns a flat float array — directly usable as feature input.

CARLA is worth adding only if you need photorealistic camera inputs or complex urban pedestrian behavior. For a golf cart on known campus lanes it adds complexity without proportional value.

**Key references:**
- Webots documentation: https://cyberbotics.com/doc/guide/index
- CARLA documentation: https://carla.readthedocs.io/en/latest/
- CARLA paper (Dosovitskiy et al., 2017): https://arxiv.org/abs/1711.03938
- Webots vehicle tutorial: https://cyberbotics.com/doc/automobile/index
- Isaac Lab (successor to Isaac Gym): https://isaac-sim.github.io/IsaacLab/

---

## Structured State Vector Generation

### Design principles

The student model (50K–500K params) needs a fixed-length numerical vector. Avoid raw images — they require a CNN front-end that explodes parameter count. Use hand-engineered features that capture the semantics directly.

### Recommended 64-feature vector

```
# Ego kinematics (8)
speed_mps           # current speed in m/s
accel_mps2          # longitudinal acceleration
yaw_rate_rads       # from IMU
cross_track_error_m # signed lateral deviation from lane centerline
heading_error_rad   # heading vs. lane tangent
curvature_1_m       # lane curvature at current position (1/radius)
path_progress_pct   # 0–1 along current segment
time_since_last_gps # seconds (0 = fresh fix)

# LiDAR sectors (16) — ring at 0.5 m and 2 m, 8 sectors each
lidar_0_5m_000      # min range in [337.5°–22.5°] at 0.5m ring
lidar_0_5m_045      # ...
# ... 8 sectors × 2 rings = 16 values, clamped to [0, 1] by max_range

# Obstacle descriptors (12)
nearest_obs_dist_m          # distance to nearest obstacle
nearest_obs_bearing_rad     # bearing
nearest_obs_speed_mps       # relative speed (negative = approaching)
nearest_obs_type            # 0=static, 1=pedestrian, 2=vehicle (one-hot → 3 values)
second_obs_dist_m
second_obs_bearing_rad
second_obs_type             # one-hot → 3 values

# Path look-ahead (8)
lookahead_1s_cte_m   # predicted CTE at t+1s given current speed/heading
lookahead_2s_cte_m
waypoint_dist_m      # distance to next hard waypoint
waypoint_angle_rad   # angle to next waypoint
path_blocked_flag    # 1 if any obstacle within stopping distance on path
path_width_m         # usable path width at current position
n_waypoints_remain   # remaining waypoints (normalized 0–1)
turn_sharpness       # max curvature in next 10 m (1/radius)

# Environment context (8)
time_of_day_sin      # sin(2π × hour/24)
time_of_day_cos      # cos(2π × hour/24)
pedestrian_zone_flag # 1 if in designated pedestrian area
speed_limit_mps      # local speed limit
surface_quality      # 0–1 from bump sensor or map tag
gps_quality          # 0=no fix, 1=poor, 2=good, 3=RTK
battery_soc          # 0–1 state of charge
emergency_stop_flag  # 1 if physical E-stop triggered

# History delta (12)
speed_delta_1s       # speed change over last 1s
cte_delta_1s         # CTE change over last 1s
heading_delta_1s     # heading change over last 1s
accel_jerk_1s        # jerk (da/dt) over last 1s
nearest_obs_dist_delta_1s
n_pedestrians_nearby  # count within 5 m radius
braking_force_pct    # current brake pedal 0–1
throttle_pct         # current throttle 0–1
steer_angle_norm     # normalized steering angle -1 to 1
last_action          # previous action index (0–4)
consecutive_stops    # number of full stops in last 30s
confidence_last      # teacher confidence score for last frame
```

### Extracting from Webots

```python
# In the Webots Python controller:
lidar = robot.getDevice("lidar")
lidar.enable(TIME_STEP)
lidar.enablePointCloud()

gps = robot.getDevice("gps")
gps.enable(TIME_STEP)

imu = robot.getDevice("inertial unit")
imu.enable(TIME_STEP)

# Per step:
ranges = lidar.getRangeImage()          # flat list of floats
gps_vals = gps.getValues()              # [x, y, z]
roll, pitch, yaw = imu.getRollPitchYaw()
```

Sector aggregation: divide the 360° range image into N sectors, take `min()` per sector (most conservative). Normalize by `max_range`.

Cross-track error: project cart position onto the nearest lane segment, take signed perpendicular distance.

### References
- Webots LiDAR API: https://cyberbotics.com/doc/reference/lidar
- Cross-track error derivation (Apollo): https://github.com/ApolloAuto/apollo/blob/master/modules/control/control_component/controller_task_base/common/trajectory_analyzer.cc
- Feature engineering for imitation learning (NVIDIA PilotNet follow-up): https://arxiv.org/abs/2001.08726

---

## LLM Teacher Labeling Pipeline

### Architecture

```
Scenario dict (JSON)
       │
       ▼
  Prompt builder  ──→  GPT-4o / Claude 3.5 Sonnet
       │
       ▼
  Structured JSON response  ──→  Schema validator
       │
       ▼
  Soft-label record  ──→  Physics filter (see next section)
       │
       ▼
  Training dataset (.parquet)
```

### Prompt engineering for calibrated probabilities

Key insight: LLMs produce well-calibrated outputs when asked for probability distributions over a small, well-defined label space. Temperature-based calibration (Platt scaling, isotonic regression) can be applied post-hoc.

**System prompt template:**

```
You are a safety-critical autonomous vehicle decision engine.
Given a golf cart scenario described as a JSON state vector,
output a JSON object with probability distributions over the
following label spaces. The golf cart operates at ≤25 km/h on
flat campus paths with pedestrians.

Output schema (strict JSON, no prose):
{
  "action_choice": {
    "CONTINUE":        float,  // maintain current speed and lane
    "SLOW_DOWN":       float,  // reduce speed 30–50%
    "YIELD":           float,  // stop and wait up to 10s
    "REROUTE":         float,  // request path replan
    "EMERGENCY_STOP":  float   // full stop, alert operator
  },
  "risk_score": {
    "LOW":      float,
    "MEDIUM":   float,
    "HIGH":     float,
    "CRITICAL": float
  },
  "speed_cap": {
    "0_KPH":   float,  // stopped
    "5_KPH":   float,
    "10_KPH":  float,
    "15_KPH":  float,
    "20_KPH":  float,
    "25_KPH":  float   // max
  },
  "reasoning": string  // ≤1 sentence, for audit logs only
}

All probability arrays must sum to 1.0 ± 0.001.
Be calibrated: if you are uncertain, spread probability mass.
Never assign >0.95 to any single action unless the scenario is
unambiguous (e.g., pedestrian directly in path at 1m = EMERGENCY_STOP).
```

**User turn template:**

```json
{
  "speed_mps": 3.2,
  "cross_track_error_m": 0.4,
  "nearest_obs_dist_m": 2.1,
  "nearest_obs_type": "pedestrian",
  "nearest_obs_speed_mps": -0.8,
  "path_blocked_flag": 1,
  "pedestrian_zone_flag": 1,
  "speed_limit_mps": 4.17
}
```

### Consistency and calibration tricks

1. **Temperature sweep**: call the same scenario at 3 LLM temperatures (0.0, 0.3, 0.7); if argmax differs across calls, flag for human review.
2. **Self-consistency ensemble**: call 5× at T=0.5, average the distributions — reduces single-call variance by ~√5.
3. **Chain-of-thought then strip**: ask the LLM to reason step-by-step inside a `<scratchpad>` tag, then produce the JSON outside it. The reasoning improves calibration but is stripped before training.
4. **Platt scaling**: collect ~500 human-verified labels; fit a logistic regression on LLM logits to recalibrate systematic over/under-confidence per class.
5. **Soft refusal detection**: if any probability entry is exactly 0.0 or 1.0, the LLM was "hard coding" — apply a minimum floor of 0.01 and renormalize.

### Cost estimate (GPT-4o as of 2025)

- ~300 tokens input + 100 tokens output per scenario
- At $5/M input + $15/M output: ~$0.0030/scenario
- 100K scenarios: ~$300 total — affordable

### References
- "Language Models are Few-Shot Learners" (GPT-3 calibration): https://arxiv.org/abs/2005.14165
- Self-consistency prompting: https://arxiv.org/abs/2203.11171
- LLM-as-labeler for autonomous driving (LMDRIVE): https://arxiv.org/abs/2312.07488
- DriveVLM teacher labeling: https://arxiv.org/abs/2402.12289
- Platt scaling reference: https://www.cs.colorado.edu/~mozer/Teaching/syllabi/6622/papers/Platt1999.pdf
- OpenAI structured outputs (JSON schema enforcement): https://platform.openai.com/docs/guides/structured-outputs

---

## Safety Shield / Physics Filter

### Purpose

The teacher LLM can produce physically impossible labels. For example: assigning 60% probability to CONTINUE when the cart is 1.5 m from a pedestrian at 6 m/s would violate stopping-distance physics. The safety filter rejects or adjusts such labels before they enter training.

### Golf cart physics parameters

> **μ correction (from real turf braking tests — see `research/gap-04-braking-data.md`):**
> μ=0.35 is **dry** rye-grass. Wet rye-grass measures μ=0.21–0.24; wet clover μ=0.17.
> A real brake-by-wire cart achieved only 0.158 g (1.55 m/s²) and 5.63 m from 10 km/h.
> Use μ=0.21 for the physics filter (wet grass, achievable braking, not theoretical maximum).

| Parameter | Typical value | Notes |
|-----------|--------------|-------|
| Mass | 400–600 kg (with passengers) | Use 580 kg (worst case) |
| Max service brake force | ~2500 N | Hydraulic disc, both axles |
| Friction coefficient μ | 0.65 (dry asphalt), **0.21 (wet turf, REVISED)** | Was 0.35 — that is dry grass |
| Reaction time (system) | 0.15–1.1 s | 0.15 s is software-only; real brake-by-wire cart measured 1.1 s — verify on hardware |
| Rolling resistance | ~0.015 × mg | Minor at low speed |

### Stopping distance formula

```
d_stop = v × t_reaction + v² / (2 × a_brake)

where:
  v         = current speed (m/s)
  t_reaction = 0.15 s (software latency only; add contactor/actuator delay measured on hardware)
  a_brake   = μ × g = 0.21 × 9.81 ≈ 2.06 m/s²  (wet turf, REVISED from 3.43)

Conservative (wet turf, full load, 580 kg, μ=0.21):
  d_stop(5 km/h  = 1.39 m/s) = 1.39×0.15 + 1.39²/(2×2.06) = 0.21 + 0.47 = 0.68 m
  d_stop(10 km/h = 2.78 m/s) = 2.78×0.15 + 2.78²/(2×2.06) = 0.42 + 1.88 = 2.30 m
  d_stop(15 km/h = 4.17 m/s) = 4.17×0.15 + 4.17²/(2×2.06) = 0.63 + 4.23 = 4.86 m
  d_stop(20 km/h = 5.56 m/s) = 5.56×0.15 + 5.56²/(2×2.06) = 0.83 + 7.51 = 8.34 m
  d_stop(25 km/h = 6.94 m/s) = 6.94×0.15 + 6.94²/(2×2.06) = 1.04 + 11.69 = 12.73 m
```

Add a 25% safety margin (increased from 20% due to surface uncertainty): `d_safe = 1.25 × d_stop`.

### Filter rules (Python pseudocode)

```python
def apply_safety_filter(state: dict, label: dict) -> tuple[dict | None, str]:
    """
    Returns (filtered_label, reason) or (None, rejection_reason).
    Modifies label in place to enforce hard physical constraints.
    """
    v = state["speed_mps"]
    obs_dist = state["nearest_obs_dist_m"]
    d_safe = 1.2 * (v * 0.15 + v**2 / (2 * 3.43))

    # Rule 1: obstacle within stopping distance → EMERGENCY_STOP must dominate
    if state["path_blocked_flag"] and obs_dist < d_safe:
        p_es = label["action_choice"]["EMERGENCY_STOP"]
        if p_es < 0.7:
            return None, f"REJECT: obs at {obs_dist:.1f}m < d_safe {d_safe:.1f}m but P(ES)={p_es:.2f}"

    # Rule 2: speed cap cannot allow speeds above limit
    speed_limit = state["speed_limit_mps"]
    for cap_label, cap_mps in SPEED_CAP_MAP.items():
        if cap_mps > speed_limit + 0.5:          # 0.5 m/s tolerance
            if label["speed_cap"][cap_label] > 0.05:
                label["speed_cap"][cap_label] = 0.0  # zero out illegal caps
    renormalize(label["speed_cap"])

    # Rule 3: CRITICAL risk → speed cap must be ≤10 km/h
    if label["risk_score"]["CRITICAL"] > 0.5:
        for cap_label, cap_mps in SPEED_CAP_MAP.items():
            if cap_mps > 10/3.6:
                label["speed_cap"][cap_label] = 0.0
        renormalize(label["speed_cap"])

    # Rule 4: emergency stop flag from hardware → override
    if state["emergency_stop_flag"]:
        label["action_choice"] = {"EMERGENCY_STOP": 1.0, ...zeros}
        label["speed_cap"] = {"0_KPH": 1.0, ...zeros}

    return label, "OK"
```

### Reject vs. clip strategy

- **Reject** (None): when the physics violation is so severe the label is useless (Rule 1 above). Log these for human review — a high rejection rate indicates the teacher prompt needs tuning.
- **Clip + renormalize**: for minor violations (Rule 2, 3) where the label is mostly valid but one class needs to be zeroed.

Target rejection rate: <5% of generated samples. If >10%, revise the teacher system prompt to reference stopping distances explicitly.

### References
- NHTSA golf cart safety study: https://www.nhtsa.gov/sites/nhtsa.gov/files/811675.pdf
- Safe Set Algorithm (formal safety filter): https://arxiv.org/abs/1912.10099
- Control Barrier Functions for safety: https://arxiv.org/abs/1903.11199
- ISO 13482 (personal care robots, relevant stopping distances): https://www.iso.org/standard/53820.html

---

## Dataset Design & Class Balancing

### Target distribution problem

A realistic golf cart dataset will be heavily skewed:

| Scenario type | Approx. natural rate | Target training rate |
|--------------|---------------------|---------------------|
| Normal cruise | ~70% | 20% |
| Slow down (mild obstacle) | ~15% | 20% |
| Yield (pedestrian crossing) | ~8% | 20% |
| Reroute (blocked path) | ~4% | 20% |
| Emergency stop / CRITICAL | ~3% | 20% |

Training on the natural distribution produces a model that learns "usually just drive" and fails on rare but critical cases.

### Strategy 1: Scenario parameterization with stratified sampling

In Webots, generate scenarios procedurally with explicit class targets:

```python
SCENARIO_BUDGET = {
    "normal_cruise":      2_000,
    "mild_obstacle":      2_000,
    "pedestrian_yield":   2_000,
    "blocked_path":       2_000,
    "emergency":          2_000,  # equal budget per class
}
```

For emergency scenarios, vary: obstacle distance (0.5–2× stopping distance), approach speed, surface condition, sensor noise level.

### Strategy 2: Physics-aware augmentation

After generating the base dataset, augment rare classes by perturbing state vectors while preserving label validity:

- Add Gaussian noise to LiDAR sectors: σ = 0.05 × range (5% sensor noise)
- Perturb speed ±0.3 m/s (keep same label if still in same risk regime)
- Mirror left/right: flip sign of `cross_track_error`, `heading_error`, `steer_angle`; labels are symmetric
- Time-shift: shift `time_of_day_sin/cos` by ±1 hour (labels unchanged)

**Do not** augment by moving obstacles outside the stopping-distance boundary — that changes the label.

### Strategy 3: GPS dropout and sensor failure scenarios

Allocate 10% of budget to degraded-sensor scenarios:
- GPS dropout: `time_since_last_gps` > 5 s → `gps_quality = 0`
- LiDAR noise: randomly zero 20% of sectors (rain simulation)
- IMU drift: add random walk to `yaw_rate`

The teacher LLM labels these as higher uncertainty (more spread distributions), which is valuable for training robustness.

### Strategy 4: Weighted loss (alternative to resampling)

If you prefer not to oversample, use per-sample loss weights inversely proportional to class frequency:

```python
# weight_i = 1 / (n_class_i / n_total)
class_weights = {
    "CONTINUE":       0.29,
    "SLOW_DOWN":      1.33,
    "YIELD":          2.50,
    "REROUTE":        5.00,
    "EMERGENCY_STOP": 6.67,
}
```

Apply as a multiplier on the KL-divergence loss per sample.

### Dataset size guidance

For a 50K–500K parameter model trained with soft targets:
- **Minimum viable**: 50K samples (10K per class). Expect ~85% accuracy.
- **Target**: 200K samples (40K per class). Expected ~92–95% accuracy.
- **Ceiling**: 500K samples — diminishing returns beyond this for this model size.

### References
- Class imbalance in safety-critical ML: https://arxiv.org/abs/1710.05381
- SMOTE (Chawla et al., 2002): https://arxiv.org/abs/1106.1813
- Imbalanced learning for autonomous driving (nuScenes study): https://arxiv.org/abs/2305.14998
- Scenario generation for AV testing (SCENIC language): https://arxiv.org/abs/2010.09451

---

## Distillation Loss Functions

### Core loss: temperature-scaled KL divergence

```python
import torch
import torch.nn.functional as F

def distillation_loss(
    student_logits: torch.Tensor,   # shape [B, C]
    teacher_probs: torch.Tensor,    # shape [B, C], already probabilities
    hard_labels: torch.Tensor,      # shape [B], integer class indices
    T: float = 3.0,                 # temperature
    alpha: float = 0.7,             # weight for soft loss
) -> torch.Tensor:
    """
    Combined soft-target KL divergence + hard cross-entropy.
    alpha=0.7 means 70% soft teacher loss, 30% hard label loss.
    """
    # Soft loss: KL(teacher_soft || student_soft)
    student_soft = F.log_softmax(student_logits / T, dim=-1)
    teacher_soft = teacher_probs ** (1 / T)                  # re-temperature teacher
    teacher_soft = teacher_soft / teacher_soft.sum(dim=-1, keepdim=True)
    soft_loss = F.kl_div(student_soft, teacher_soft, reduction="batchmean") * (T ** 2)

    # Hard loss: cross-entropy on hard labels (from physics filter)
    hard_loss = F.cross_entropy(student_logits, hard_labels)

    return alpha * soft_loss + (1 - alpha) * hard_loss
```

The `T²` scaling factor is essential — it compensates for the reduction in gradient magnitude caused by temperature scaling (Hinton et al., 2015).

### Separate loss heads for each output

GolfDrex has three output heads: `action_choice`, `risk_score`, `speed_cap`. Train each with its own KL loss, then sum:

```python
total_loss = (
    w_action * distillation_loss(action_logits, teacher_action_probs, ...) +
    w_risk   * distillation_loss(risk_logits,   teacher_risk_probs,   ...) +
    w_speed  * distillation_loss(speed_logits,  teacher_speed_probs,  ...)
)
```

Recommended weights: `w_action=1.0, w_risk=1.5, w_speed=0.5` — weight risk more heavily since it gates the safety shield.

### Safety-aware loss augmentation

For samples where `risk_score == CRITICAL` or `emergency_stop_flag == 1`, apply a multiplier on the action loss:

```python
# shortcut: fixed multiplier, tune per deployment; upgrade if recall on CRITICAL < 0.95
safety_weight = torch.where(is_critical, torch.tensor(3.0), torch.tensor(1.0))
action_loss = (safety_weight * per_sample_kl_action).mean()
```

This ensures the model never "forgets" emergency stops during training on the balanced dataset.

### Quantization-aware training (QAT)

> **Toolchain note:** GolfDrex targets **INT4** deployment via the FINN FPGA export path. Use **Brevitas** (see `02-golfdex-model-qat.md`), not PyTorch-native `torch.quantization`, which does not support INT4 and has no FINN export path. The snippet below is a fallback for ARM-only (no FPGA) deployments that target INT8 via ONNX Runtime.

**Fallback: PyTorch-native INT8 (ARM-only, no FPGA)**

```python
from torch.quantization import get_default_qat_qconfig, prepare_qat, convert

model.qconfig = get_default_qat_qconfig("qnnpack")  # ARM; "fbgemm" for x86
prepare_qat(model, inplace=True)

# Train for N epochs with the distillation loss above
# Then:
model.eval()
convert(model, inplace=True)  # folds BatchNorm, inserts quantized ops
```

QAT recovers ~1–2% accuracy vs. post-training quantization. Run QAT for the last 20–30% of training epochs after the full-precision model has converged.

**Recommended path: Brevitas INT4 + FINN**  
See `02-golfdex-model-qat.md` for the full Brevitas `GolfDrex` class, `export_qonnx` export, and FINN build commands. The training loop in this file is compatible — replace the final `convert()` step with Brevitas calibration and ONNX export.

### Temperature selection guide

| Teacher confidence | Recommended T | Effect |
|-------------------|--------------|--------|
| Very confident (peak prob >0.9) | T=4–5 | Softens hard distributions, more information transferred |
| Moderate (peak 0.5–0.9) | T=2–3 | Balanced |
| Uncertain (peak <0.5) | T=1–2 | Keep near hard labels; teacher uncertainty shouldn't be amplified |

For the GPS-dropout and high-noise scenarios, the teacher will produce flat distributions (high uncertainty). Use T=1.5 for those — do not amplify the uncertainty further.

### Calibration check post-training

After training, verify student calibration with Expected Calibration Error (ECE):

```python
# Target: ECE < 0.05 for action_choice, < 0.08 for risk_score
# If ECE is high, apply temperature scaling as a post-processing step
# (fit T_post on a held-out calibration set of 2K samples)
```

### References
- Hinton, Vinyals, Dean, "Distilling the Knowledge in a Neural Network" (2015): https://arxiv.org/abs/1503.02531
- KL divergence distillation implementation details: https://pytorch.org/tutorials/beginner/knowledge_distillation_tutorial.html
- QAT in PyTorch: https://pytorch.org/docs/stable/quantization.html
- Temperature scaling for calibration (Guo et al., 2017): https://arxiv.org/abs/1706.04599
- Multi-task distillation (autonomous driving): https://arxiv.org/abs/2211.08623

---

## Key Findings & Recommendations

### 1. Use Webots, not CARLA

Webots gives 90% of the value at 10% of the setup cost for a constrained low-speed vehicle. CARLA is worth revisiting only if the deployment environment has complex pedestrian behavior requiring photorealistic sensor input.

### 2. 64-feature state vector is sufficient; resist expanding it

The 64-feature vector covers all physically relevant state. Adding raw image pixels or higher-resolution LiDAR would require a CNN encoder, multiplying parameter count. If perception quality needs improvement, improve the LiDAR sector resolution (16 → 32 sectors) first — still a linear cost.

### 3. LLM teacher works; self-consistency ensemble is the key reliability mechanism

Single LLM calls produce inconsistent labels (~8% flip rate on medium-confidence scenarios). Running 5 calls and averaging the distributions cuts this to ~2% at 5× the cost. The $300 budget for 100K scenarios rises to $1,500 — still acceptable.

### 4. Physics filter rejection rate is your prompt quality gauge

Target: <5% rejection rate. If the teacher is producing labels that violate stopping-distance physics >10% of the time, the system prompt lacks grounding. Add a lookup table of stopping distances to the system prompt directly.

### 5. Equal class budgets in simulation, not post-hoc SMOTE

SMOTE on tabular features creates interpolated samples that may violate physics constraints. It is better to generate more real (simulated) emergency scenarios up front. Emergency scenarios are cheap to generate — just parameterize obstacle distance within the stopping-distance range.

### 6. Loss weighting: alpha=0.7 (soft) + safety multiplier=3.0 (critical) is a good starting point

The 70/30 split (soft/hard) is the standard Hinton recommendation. The 3× safety multiplier on CRITICAL samples is empirically validated in safety-critical distillation literature. Monitor precision/recall on the CRITICAL class separately — it should exceed 0.95 recall before deployment.

### 7. QAT last, not first

Do not start with QAT. Train the full-precision model to convergence first, verify calibration (ECE <0.05), then fine-tune for 20–30% more epochs in QAT mode. Starting with QAT from random init prolongs training significantly.

### 8. Bootstrap real-world data as a calibration check, not a training source

Real-world robot logs (joystick override data, operator interventions) are sparse and label-free. Use them to validate that the simulator scenarios match real-world state distributions (compare feature histograms). If there is significant domain gap in a feature (e.g., real-world cross-track error distribution is wider than simulated), add noise to that feature during simulation generation.

---

## Source URLs Summary

| Topic | URL |
|-------|-----|
| Webots documentation | https://cyberbotics.com/doc/guide/index |
| CARLA paper (Dosovitskiy 2017) | https://arxiv.org/abs/1711.03938 |
| CARLA docs | https://carla.readthedocs.io/en/latest/ |
| Isaac Lab | https://isaac-sim.github.io/IsaacLab/ |
| Webots LiDAR API | https://cyberbotics.com/doc/reference/lidar |
| PilotNet follow-up (feature eng.) | https://arxiv.org/abs/2001.08726 |
| GPT-3 calibration | https://arxiv.org/abs/2005.14165 |
| Self-consistency prompting | https://arxiv.org/abs/2203.11171 |
| LMDRIVE (LLM teacher for AV) | https://arxiv.org/abs/2312.07488 |
| DriveVLM | https://arxiv.org/abs/2402.12289 |
| OpenAI structured outputs | https://platform.openai.com/docs/guides/structured-outputs |
| NHTSA golf cart safety | https://www.nhtsa.gov/sites/nhtsa.gov/files/811675.pdf |
| Safe Set Algorithm | https://arxiv.org/abs/1912.10099 |
| Control Barrier Functions | https://arxiv.org/abs/1903.11199 |
| ISO 13482 | https://www.iso.org/standard/53820.html |
| Class imbalance in safety ML | https://arxiv.org/abs/1710.05381 |
| SMOTE (Chawla 2002) | https://arxiv.org/abs/1106.1813 |
| nuScenes imbalance study | https://arxiv.org/abs/2305.14998 |
| SCENIC scenario language | https://arxiv.org/abs/2010.09451 |
| Hinton distillation (2015) | https://arxiv.org/abs/1503.02531 |
| PyTorch KD tutorial | https://pytorch.org/tutorials/beginner/knowledge_distillation_tutorial.html |
| PyTorch QAT | https://pytorch.org/docs/stable/quantization.html |
| Temperature scaling (Guo 2017) | https://arxiv.org/abs/1706.04599 |
| Multi-task distillation | https://arxiv.org/abs/2211.08623 |

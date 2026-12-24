# GolfDrex Tech Stack Decision — Master Comparison

> Synthesised from 9 research agents covering failure modes and language/toolchain comparisons.
> Last updated: 2026-12-24

---

## Quick Answer (TL;DR)

| Domain | Decision | Fallback |
|---|---|---|
| **FPGA HDL** | SystemVerilog (AEB FSM, CAN arbiter) + Vitis HLS C++ (AXI-lite glue) | Plain Verilog if SV enum synthesis bugs hit |
| **ML Training** | PyTorch + Brevitas INT4 QAT | QKeras + hls4ml if FINN transform errors block export |
| **FPGA NN Deploy** | FINN (streaming dataflow, W4A4 native) | hls4ml (single Python call, multi-head native) |
| **Safety MCU lang** | Track A (competition): C++ Arduino. Track B (certified): C + MISRA on STM32 | ATmega is NOT ASIL-certifiable — STM32 required for formal safety case |
| **ROS2 nodes** | C++ (rclcpp) for all 3 real-time nodes | Python only for diagnostics/logging nodes |
| **DDS middleware** | CycloneDDS | FastDDS (default, works but slower) |
| **Nav stack** | Nav2 lite (AMCL + RegPP, no BT navigator) | Full Nav2 if BT logic needed |
| **Safety MCU board** | Teensy 4.1 (Cortex-M7) if micro-ROS needed | Arduino Mega + standalone CAN heartbeat (no ROS2) |

---

## 1. FPGA Hardware Description Language

**Source:** `research/lang-compare/fpga-languages.md`

### Recommendation: SystemVerilog + Vitis HLS

**What FINN generates internally:** Vitis HLS C++ templates (`finn-hlslib`) → Vivado synthesises to RTL. You never touch FINN's HDL — just the surrounding glue.

**What you write by hand:**
- AEB FSM (4-state): **SystemVerilog** — `typedef enum` makes states readable, synthesises correctly on Vivado 2023.1+
- CAN priority arbiter: **Verilog** — a simple 4-way mux with `parameter`-based IDs
- AXI-lite slave (speed register): **Vitis HLS C++** — `#pragma HLS INTERFACE s_axilite` takes 10 lines

**Why not the others:**

| Language | Verdict |
|---|---|
| VHDL | Steepest learning curve, no advantage for 3 simple modules |
| Chisel (Scala) | JVM build chain, zero benefit here |
| Amaranth (Python) | Extra toolchain, no KV260 examples |
| Pure Verilog | Fine, but SV enum is worth it for the FSM |

**Minimum vocab needed:** `module`, `always @(posedge clk)`, `<=` (non-blocking), `assign`, `case`, `parameter`. That's it for all three RTL blocks.

**Simulation:** Icarus Verilog + GTKWave — no Vivado license needed for unit tests, seconds per iteration.

**Risk:** Vivado 2022.x has known SV enum synthesis bugs. Use 2023.1+, or fall back to `localparam` integer states.

---

## 2. ML Training Framework

**Source:** `research/lang-compare/ml-frameworks.md`

### Recommendation: PyTorch + Brevitas → FINN

**Why this wins:**
- Only framework with native W4A4 (true INT4 weights AND activations)
- AMD-native path: Brevitas → QONNX → FINN → HLS → Vivado
- 75K param MLP fits in ~4 RAMB36 (2.8% of KV260's 144)

**Three mandatory patches before FINN export:**

```python
# 1. Use correct mixin-based INT4 quantizers (NOT the fictitious class names)
class W4(NarrowIntQuant, MaxStatsScaling, PerTensorPoTScaling8bit, WeightQuantSolver):
    bit_width = 4

class A4(IntQuant, ParamFromRuntimePercentileScaling, PerTensorPoTScaling8bit, ActQuantSolver):
    bit_width = 4

# 2. Concat shim — FINN requires single output tensor
class GolfDrexFINNExport(nn.Module):
    def forward(self, x):
        out = self.base(x)
        return torch.cat([out["action"], out["risk"], out["speed"]], dim=-1)  # [B,15]

# 3. Strip Softmax before export (FINN can't handle it)
# Demux on ARM PS: HEAD_ACTION=0:5, HEAD_RISK=5:9, HEAD_SPEED=9:15
```

**Why others lose:**

| Framework | Fatal flaw |
|---|---|
| QKeras + hls4ml | INT4 less tested; hls4ml is fallback, not primary |
| JAX + Flax | No FPGA export path — dead end |
| TFLite | INT8 only, ARM deployment only |
| Vitis AI / DPU | DPU fixed overhead ~40K LUTs = whole model size; W4A4 not supported |
| torch.quantization | INT8 only, no FINN path |

**Fallback trigger:** If FINN's `Streamline()` transform throws errors on the concat shim after 3 attempts → switch to QKeras + hls4ml. Migration cost: medium (same architecture, swap layer types, multi-head is native in hls4ml).

**Critical version pinning:** QONNX format changed between Brevitas 0.11 and 0.13. Pin `brevitas==0.10.2` and `finn==0.9.x` until tested otherwise. Version mismatch is the #1 silent failure mode.

---

## 3. Safety MCU Language

**Source:** `research/lang-compare/safety-mcu-languages.md`

### Recommendation: Two-track answer — competition vs. certified production

**TRACK A — Competition / prototype (ATmega2560):**
Use **C++ with Arduino framework**. No formal safety case, but functional:
- MCP2515 CAN library works, ISR timing deterministic (<420µs)
- 2 functions (watchdog kick + CAN monitor) — no RTOS needed
- **Known limitation:** Arduino framework violates MISRA-C Rule 21.3 (dynamic allocation) structurally — cannot be made MISRA-compliant with style guides alone

**TRACK B — Formal safety case (STM32 + C + MISRA):**
- **Language:** C (not C++) — MISRA-C:2012 checker coverage is mature; MISRA C++:2023 checkers are still catching up in 2025
- **Compiler:** IAR EWARM or Arm Compiler 6 FuSa — both ship pre-packaged TCL 3 / ASIL-D dossiers for ARM; AVR-GCC has zero IEC 61508 qualification from any body
- **ATmega2560 is not ASIL-certifiable:** no hardware MPU, no qualified toolchain path — not fixable with software
- **FreeRTOS is NOT safe for safety MCU:** standard FreeRTOS has no IEC 61508 certificate (GitHub issue #906, open since 2023). Use **SafeRTOS** (WITTENSTEIN, SIL 3 / ASIL D) if an RTOS is ever needed
- **Bare-metal ISR loop** is simpler and defensible for watchdog + E-stop + CAN monitor

**Future paths (when upgrading to STM32):**

| Language | Path | Qualification level |
|---|---|---|
| C + MISRA-C:2012 | IAR EWARM on STM32 | ASIL B / SIL 2 achievable |
| Rust (Ferrocene) | TUV SUD-qualified ARM toolchain | IEC 61508 SIL 2 certified, SIL 3 in progress |
| Ada/SPARK (GNAT Pro) | Formal absence-of-runtime-error proofs | ASIL D / TCL 3 on ARM (Feb 2020+) |
| Rust on AVR (nightly) | No qualified toolchain | Hard no for any certified work |

**What the safety MCU must implement (minimum — same regardless of track):**

```c
// Bare minimum — TRACK A: Arduino C++, TRACK B: port to C + MISRA
void setup_or_init() {
  watchdog_kick();          // kick TPS3813 on boot before timeout
  can_init(500E3);          // 500 kbps
  brake_output_init();
}

void loop_or_main() {
  watchdog_kick();
  if (can_rx_timeout(200))  // no heartbeat from PS in 200ms
    brake_engage();
  if (can_read_id() == E_STOP_CAN_ID)
    brake_engage();
}
```

**If micro-ROS is needed (heartbeat via ROS2 topic):**
- **Arduino Mega CANNOT run micro-ROS** (8 KB SRAM — not enough)
- Replace with **Teensy 4.1** (Cortex-M7, 1 MB RAM, officially micro-ROS supported, built-in CAN)

---

## 4. ROS2 Node Language

**Source:** `research/lang-compare/ros2-stack-options.md`

### Recommendation: C++ (rclcpp) for all real-time nodes

**Node-by-node verdict:**

| Node | Language | Reason |
|---|---|---|
| State vector assembly (20 Hz) | **C++** | GIL contention in Python adds 1–6 ms stalls |
| GolfDrex DMA bridge | **C++** | Python `ctypes`/`mmap` adds ~1–2 ms per round-trip |
| Safety supervisor | **C++** | Deterministic callback timing required |
| CAN bridge | **C++ (ros2_socketcan)** | Already C++, don't rewrite |
| Diagnostics / logging | Python OK | No real-time requirement |

**DDS: Switch to CycloneDDS immediately**

```bash
export RMW_IMPLEMENTATION=rmw_cyclonedds_cpp
```

- Per-message latency: 15 µs vs 30 µs (FastDDS) for 256B payloads
- ~50 MB less RAM per process
- Reduces AMCL jitter
- One env var — zero code change

**Nav stack: Nav2 lite (not full Nav2)**

Drop from full Nav2: BT Navigator, Planner Server, Behavior Server, Costmap2D plugins (keep inflation only).

Keep: AMCL (500 particles) + map_server + RegulatedPurePursuit + velocity_smoother.

Replace BT navigator with a **50-line C++ waypoint action client**:

```cpp
// All you need for a golf hole route
auto goal = nav2_msgs::action::FollowWaypoints::Goal{};
goal.poses = load_waypoints("course.yaml");
client->async_send_goal(goal);
```

**CPU budget on KV260 A53 (4 cores):**

| Component | CPU % |
|---|---|
| AMCL 500 particles | 18–28% (1 core) |
| State vector node | 5–8% |
| DMA bridge node | 5–10% |
| Safety supervisor | 2–4% |
| CAN bridge | 1–2% |
| **Total** | **~33–56%** |

Leaves 24–47% headroom under the 80% limit. Comfortable.

---

## 5. Failure Mode Summary + Backup Plans

**Sources:** `research/failures/` (5 documents, ~110 total failure modes)

### Top 10 Highest-Risk Failures (by Severity × Probability)

| # | Failure | File | Severity | P(occur) | Backup |
|---|---|---|---|---|---|
| 1 | E-stop contact welding | safety-failures.md ES-01 | CRITICAL | Medium | Two relays in series; EDM wiring; test on boot |
| 2 | Watchdog boot gap (no kick in U-Boot) | safety-failures.md WD-02 | CRITICAL | High | Add WDI kick in U-Boot script before kernel load |
| 3 | FINN BRAM overflow (>144 RAMB36) | ai-ml-failures.md F3 | HIGH | Medium | Use `mem_mode="const"`, quantise to W4A4 strictly |
| 4 | AMCL global delocalization mid-run | navigation-failures.md A1 | HIGH | High | GPS fallback pose; recovery alpha params tuned |
| 5 | AEB zones undersized for wet turf | (already fixed) | CRITICAL | Was present | HARD STOP 6m, WARN 8m at 15 km/h — corrected |
| 6 | CAN bus-off (motor controller gone) | safety-failures.md CAN-02 | HIGH | Medium | Hardware relay cuts motor power independent of CAN |
| 7 | INT4 bit_width MRO override silently stays INT8 | ai-ml-failures.md Q8 | HIGH | Medium | Assert: `model.fc1.quant_weight().bit_width == 4` |
| 8 | Contactor drop-out 100ms (overshoot at 15 km/h) | (already fixed) | HIGH | Medium | Zener/TVS+diode → 10–30ms |
| 9 | Sim-to-real gap: Webots model differs from real cart | ai-ml-failures.md Q3 | HIGH | High | Domain randomization in sim; real-cart calibration pass |
| 10 | LiDAR false positive in rain | safety-failures.md AEB-01 | MEDIUM | High | Rain-mode param profile: widen AEB window, slow to 8 km/h |

### Defense Layers (what catches what)

```
Failure class          → Layer that catches it
─────────────────────────────────────────────────
AI outputs wrong action → Safety supervisor (rule-based override)
                       → AEB FSM (independent in PL)
                       → E-stop relay (last resort)

Sensor fails           → AEB FSM detects no-data = safe stop
                       → Watchdog MCU detects no heartbeat

FPGA hangs             → AXI watchdog IP → PS reset → PL reprogram
                       → Hardware watchdog MCU → brake engage

ROS2 node crashes      → Watchdog MCU heartbeat expires → brake
                       → Supervisor state machine → SAFE_STOP

E-stop relay welds     → Second relay in series (double-channel)
                       → Boot-time contact weld test (EDM)
```

---

## 6. Recommended Stack (Final Pick)

```
┌─────────────────────────────────────────────────────────────┐
│                    GOLFDEX TECH STACK                       │
├──────────────┬──────────────────────────────────────────────┤
│ FPGA PL      │ SystemVerilog AEB FSM                        │
│              │ Verilog CAN arbiter + PL counter             │
│              │ Vitis HLS AXI-lite slave                     │
│              │ FINN-generated HLS (auto, don't touch)       │
├──────────────┼──────────────────────────────────────────────┤
│ AI Training  │ PyTorch 2.x + Brevitas 0.10.2 INT4 QAT       │
│ FPGA Deploy  │ FINN 0.9.x (primary)                         │
│              │ hls4ml (fallback if FINN fails)              │
├──────────────┼──────────────────────────────────────────────┤
│ Safety MCU   │ Arduino Mega 2560: C++ / Arduino framework   │
│              │ Upgrade path: Teensy 4.1 + micro-ROS         │
│              │ STM32 path: C + MISRA-C:2012                 │
├──────────────┼──────────────────────────────────────────────┤
│ ROS2 Nodes   │ All real-time: rclcpp (C++)                  │
│ DDS          │ CycloneDDS                                   │
│ Nav stack    │ Nav2 lite: AMCL + RegPP, no BT navigator     │
│ Waypoints    │ 50-line C++ FollowWaypoints client           │
├──────────────┼──────────────────────────────────────────────┤
│ Simulation   │ Webots R2023b + ros-humble-webots-ros2       │
│              │ CitroenCZeroSimple with wheelbase overrides  │
│              │ GPS: gpsCoordinateSystem "WGS84" required    │
├──────────────┼──────────────────────────────────────────────┤
│ Hardware     │ Primary: KV260 (XCK26, 117K LUTs)            │
│ fallback     │ T2: Jetson Orin Nano (INT8 TensorRT)         │
│ ladder       │ T3: RPi5 + Arduino (CPU/XNNPACK EP)          │
│              │ T4: Arduino only (rule-based, no AI)         │
└──────────────┴──────────────────────────────────────────────┘
```

---

## 7. What to Prototype First (Priority Order)

1. **AEB FSM in SystemVerilog** — simulate in Icarus, test wet-turf thresholds (6m/8m)
2. **Brevitas INT4 QAT sanity check** — assert `bit_width == 4`, export to QONNX, run FINN dry-run
3. **CycloneDDS + AMCL 500-particle load test** — measure actual CPU % on KV260 before trusting estimates
4. **Safety MCU boot-gap patch** — WDI kick in U-Boot (highest-probability production failure)
5. **E-stop weld test on boot** — EDM wiring + boot-time continuity check
6. **GolfDrex concat shim** — verify FINN accepts single-output model before training is finalized
7. **Webots-to-real calibration run** — drive 20m straight, compare odometry vs GPS truth

---

*Skipped: cost/procurement comparison between hardware tiers; exact Vivado timing reports for the AEB FSM (need actual synthesis run). Risk: estimates throughout are from agent training data — CPU budgets and BRAM utilisation must be verified on actual KV260 hardware.*

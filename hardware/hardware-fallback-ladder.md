# Hardware Fallback Ladder

> The PRD specifies AMD Kria KV260. **Actual hardware may be simpler or cheaper.** This file documents what you can achieve at each tier.

---

## Tier 1 — Full PRD (AMD Kria KV260)

| Component | Spec |
|-----------|------|
| Main SoC | AMD Kria KV260 (Zynq UltraScale+ XCK26) |
| FPGA Fabric (PL) | 117K LUTs, 144 BRAMs, 1728 DSPs |
| ARM PS | Cortex-A53 quad-core @ 1.3 GHz |
| Power | 5–15W |
| GolfDrex latency | < 100 μs (FPGA 4-bit) |
| AEB latency | < 1 μs (FPGA state machine) |
| Cost estimate | ~$250–400 |

**What you get:** Full deterministic FPGA GolfDrex + safety stack + ARM Linux path planning. The whole PRD.

---

## Tier 2 — Good (Jetson Orin Nano)

| Component | Spec |
|-----------|------|
| Main SoC | NVIDIA Jetson Orin Nano 4GB/8GB |
| AI accelerator | 1024-core Ampere GPU |
| ARM CPU | Cortex-A78AE hexa-core @ 1.5 GHz |
| GolfDrex latency | ~0.3–0.8 ms (INT8 TensorRT on Ampere GPU) |
| AEB latency | ~5–10 ms (software, needs Arduino backup) |
| Cost estimate | ~$150–250 (dev kit) |

**What you lose vs Tier 1:** No deterministic FPGA. AEB must run on a separate Arduino/MCU.
**What you gain:** Easier development, full CUDA toolchain, TensorRT for INT8 inference.

**INT4 note:** TensorRT INT4 inference is Hopper/Ada-Lovelace GPU only — Orin's Ampere iGPU does **not** support INT4. The Brevitas INT4 model must be requantized to INT8 (`QuantLinear` → INT8) before TensorRT export. Accuracy loss from INT8 vs INT4 is typically <0.5% for this model size.

**Recommended addon:** Arduino Mega for AEB/watchdog/E-stop (required — Jetson Linux is not deterministic enough for <1ms safety loops).

---

## Tier 3 — Minimal (Raspberry Pi 5 + Arduino Mega)

| Component | Spec |
|-----------|------|
| Main compute | Raspberry Pi 5 (8GB) |
| ARM CPU | Cortex-A76 quad-core @ 2.4 GHz |
| Safety MCU | Arduino Mega 2560 |
| GolfDrex latency | ~0.5–2 ms (INT8 ONNX Runtime CPU/XNNPACK EP) |
| AEB latency | < 2 ms (Arduino) |
| Cost estimate | ~$80–120 total |

**What you lose vs Tier 2:** No GPU acceleration. Inference on CPU only.
**What you gain:** Cheap, widely available, easy to repair.

**ONNX Runtime EP note:** The Qualcomm QNN Execution Provider does **not** exist on the Raspberry Pi 5 (BCM2712). Use the **CPU EP** or **XNNPACK EP** (`providers=["XnnpackExecutionProvider", "CPUExecutionProvider"]`). INT8 ONNX Runtime with XNNPACK gives ~0.5–2 ms for the 75K-param MLP — well above 20 Hz.

**Key constraint:** At 1 ms/inference, the cart travels 4.2 mm at 15 km/h per cycle. Fully acceptable. FP32 fallback is ~5ms and also safe.

**AI is optional at this tier.** If ONNX Runtime is too slow, skip GolfDrex entirely and use deterministic Pure Pursuit with fixed speed rules.

---

## Tier 4 — Bare Minimum (Arduino Mega Only)

| Component | Spec |
|-----------|------|
| MCU | Arduino Mega 2560 (or STM32 for more I/O) |
| CAN | MCP2515 SPI CAN controller + TJA1050 transceiver |
| AEB latency | < 1 ms (270–420 µs idle, ~700 µs with one arbitration loss) |
| Path following | Fixed GPS waypoints, PID steering |
| AI | None |
| Cost estimate | ~$30–50 |

**CAN priority note:** Assign AEB/E-Stop frame CAN ID `0x001` to guarantee it wins every arbitration contest via hardware bit-dominant override.

**What you get:** A safely-stopping golf cart that follows GPS waypoints. No AI, no obstacle avoidance beyond AEB.
**What you lose:** GolfDrex AI, adaptive obstacle avoidance, competition-mode SLAM.

**When to use:** Phase 1 development when main compute isn't ready. Or as the permanent safety MCU in ALL other tiers.

---

## Component Comparison Table

| Component | Tier 1 (KV260) | Tier 2 (Jetson) | Tier 3 (Pi5+Arduino) | Tier 4 (Arduino) |
|-----------|---------------|----------------|---------------------|-----------------|
| GolfDrex AI | FPGA 4-bit | INT8 GPU | FP32 CPU (optional) | None |
| AEB | FPGA (<1μs) | Arduino (<2ms) | Arduino (<2ms) | Arduino (<1ms) |
| Watchdog | FPGA | Arduino | Arduino | Arduino |
| E-stop | HW relay | HW relay | HW relay | HW relay |
| SLAM/Nav | ARM Linux | ARM Linux | Raspberry Pi | None |
| CAN bus | FPGA AXI CAN | Jetson + MCP2515 | Arduino MCP2515 | Arduino MCP2515 |
| Total cost | ~$300–500 | ~$200–350 | ~$100–200 | ~$50–100 |

---

## Decision Rule

**Always use a dedicated hardware MCU for safety regardless of tier.** The main compute (KV260/Jetson/Pi) can crash, hang, or be delayed by OS scheduling. Only dedicated hardware guarantees sub-millisecond emergency response.

**Pick the highest tier you can afford that still ships on time.** Don't let hardware uncertainty block Phase 1 development — start with Arduino Mega alone if needed.

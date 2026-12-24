# GolfDrex — Autonomous Golf Cart Project Index

**Hardware Target:** AMD Xilinx Zynq / Kria KV260  
**AI Core:** GolfDrex — 4-bit blank-slate Drex-style decision engine  
**Scope:** Offline-first real-time autonomous operation  

---

## Folder Structure

| Folder | Contents |
|--------|----------|
| `docs/` | Walkthrough, architecture, roadmap, best/worst cases |
| `research/` | Deep-dive research per domain (output from agent army) |
| `research/failures/` | Failure mode analysis: FPGA/HW, AI/ML, Nav, Safety, Competition |
| `research/lang-compare/` | Language & toolchain comparisons for each subsystem |
| `phases/` | Per-phase deliverables, exit criteria, tasks |
| `hardware/` | Sensor specs, wiring diagrams, BOM notes |
| `training/` | Dataset design, simulation config, QAT pipeline |

---

## Docs

- [walkthrough.md](docs/walkthrough.md) — Full project walkthrough
- [architecture.md](docs/architecture.md) — System architecture
- [roadmap.md](docs/roadmap.md) — Phased roadmap with exit criteria
- [best-cases.md](docs/best-cases.md) — Best-case scenarios
- [worst-cases.md](docs/worst-cases.md) — Worst-case scenarios & mitigations

## Research

- [01-fpga-kria-kv260.md](research/01-fpga-kria-kv260.md) — FPGA platform, FINN, hls4ml
- [02-golfdex-model-qat.md](research/02-golfdex-model-qat.md) — 4-bit QAT model design
- [03-sensor-fusion.md](research/03-sensor-fusion.md) — LiDAR, IMU, GPS, ultrasonic fusion
- [04-can-bus-ecu.md](research/04-can-bus-ecu.md) — CAN bus & golf cart ECU
- [05-training-pipeline.md](research/05-training-pipeline.md) — Sim distillation & dataset
- [06-gps-denied-nav.md](research/06-gps-denied-nav.md) — SLAM, dead reckoning, A*
- [07-safety-stack.md](research/07-safety-stack.md) — AEB, watchdog, E-stop, ISO 26262

### Gap Patches (correcting prior agent errors)

- [gap-01-brevitas-api.md](research/gap-01-brevitas-api.md) — INT4 quantizer class corrections
- [gap-02-kv260-benchmarks.md](research/gap-02-kv260-benchmarks.md) — A53 vs A72 CPU budget corrections
- [gap-03-webots-ros2.md](research/gap-03-webots-ros2.md) — Webots R2023b, GPS WGS84 fix
- [gap-04-braking-data.md](research/gap-04-braking-data.md) — Wet turf μ correction, AEB zones
- [gap-05-finn-multihead-fallback.md](research/gap-05-finn-multihead-fallback.md) — FINN single-output constraint

### Failure Mode Research

- [failures/fpga-hardware-failures.md](research/failures/fpga-hardware-failures.md) — 27 FPGA/HW failures
- [failures/ai-ml-failures.md](research/failures/ai-ml-failures.md) — 20 AI/ML pipeline failures
- [failures/navigation-failures.md](research/failures/navigation-failures.md) — 22 nav/localization failures
- [failures/safety-failures.md](research/failures/safety-failures.md) — 20 safety system failures
- [failures/competition-day-failures.md](research/failures/competition-day-failures.md) — Competition-day runbook

### Language & Toolchain Comparisons

- [lang-compare/fpga-languages.md](research/lang-compare/fpga-languages.md) — VHDL/SV/HLS/Chisel/Amaranth
- [lang-compare/ml-frameworks.md](research/lang-compare/ml-frameworks.md) — PyTorch/TF/JAX/Vitis AI
- [lang-compare/safety-mcu-languages.md](research/lang-compare/safety-mcu-languages.md) — C/C++/Rust/Ada for MCU
- [lang-compare/ros2-stack-options.md](research/lang-compare/ros2-stack-options.md) — rclpy/rclcpp, Nav2, DDS

### Master Decision

- **[tech-stack-decision.md](research/tech-stack-decision.md) — FINAL STACK RECOMMENDATION**

## Phases

- [phase1-safety.md](phases/phase1-safety.md)
- [phase2-localization-sim.md](phases/phase2-localization-sim.md)
- [phase3-golfdex-qat.md](phases/phase3-golfdex-qat.md)
- [phase4-fpga-integration.md](phases/phase4-fpga-integration.md)
- [phase5-field-trials.md](phases/phase5-field-trials.md)

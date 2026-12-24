# Phase 4 — FPGA Integration

**Exit criterion:** Deterministic latency < 100 μs; BRAM/LUT headroom preserved; AEB overrides AI confirmed.

## Integration Architecture on KV260

```
PS (ARM Linux)                    PL (FPGA Fabric)
─────────────────                 ─────────────────────────────
State vector assembly             AEB state machine
  (ROS2 node, 10ms)                 Ultrasonic zone check
       │                             LiDAR zone check
       │ AXI4-Stream                       │ AEB_VETO signal
       ▼                                   │
GolfDrex 4-bit core  ◄────────────────────┤
  (BRAM-resident)                          │
       │                           CAN arbiter
       │ result (3 outputs)          Priority: E-Stop > AEB > AI > Planner
       ▼                                   │
Decision consumer                          ▼
  (PS reads result via AXI-Lite)      CAN controller → ECU
```

## AXI Interface Design

```verilog
// PS writes state vector to PL-side AXI BRAM
// PL GolfDrex reads from BRAM, computes, writes result
// PS polls result register via AXI-Lite

// Key registers:
// 0x00: control (start=1, done_clear=1)
// 0x04: status (done=bit0, busy=bit1)
// 0x08–0x...: state vector (128 × 32-bit = 512 bytes)
// 0x..+: output (action_choice[5], risk_score[4], speed_cap)
```

## FINN Build Flow

```bash
# 1. Export from Brevitas
from brevitas.export import export_qonnx
export_qonnx(golfdex_model, torch.randn(1, 128), export_path="golfdex.onnx")

# 2. Run FINN transformations
from finn.util.build_dataflow import build_dataflow_cfg
build_dataflow_cfg(
    "golfdex.onnx",
    cfg=DataflowBuildConfig(
        output_dir="golfdex_finn_output",
        target_fps=10000,          # 10K inferences/sec → 100μs period
        board="KV260",
        shell_flow_type=ShellFlowType.VIVADO_ZYNQ,
        generate_outputs=[
            GenerateOutputs.BITFILE,
            GenerateOutputs.DRIVER,
        ]
    )
)

# 3. Check resource report
# golfdex_finn_output/report/post_synth_resources.xml
# BRAM_18K: target < 100 (KV260 has 144)
# LUT: target < 50K (KV260 has ~117K)
```

## HIL Verification Procedure

```python
# 1. Load 1000 scenarios from Phase 2 dataset (held-out HIL set)
# 2. Stream each state vector to FPGA via /dev/xdma0 or pynq overlay
# 3. Collect FPGA output for each
# 4. Compare to Python reference model output
# 5. Flag any discrepancy > 0.01 in any probability head

for state, expected in hil_dataset:
    fpga_output = golfdex_fpga.infer(state)
    assert max_abs_diff(fpga_output, expected) < 0.01, f"HIL mismatch: {fpga_output} vs {expected}"
```

## AEB Override Test (Critical)

```python
# Inject a scenario where:
# - Obstacle at 0.3m (AEB should trigger)
# - GolfDrex outputs CONTINUE (AI is wrong)
# - Expected: AEB veto fires, speed_cmd = 0

test_state = build_state(obstacle_distance=0.3, action_choice=CONTINUE)
inject_to_fpga(test_state)
assert can_arbiter.last_command.speed == 0, "AEB failed to override AI"
```

## Resource Budget

| Resource | KV260 Total | GolfDrex Target | Safety Logic | Remaining |
|----------|------------|----------------|-------------|-----------|
| LUT | 117,120 | 20,000 (17%) | 15,000 (13%) | 70% |
| BRAM_18K | 144 | 50 (35%) | 10 (7%) | 58% |
| DSP48 | 1,728 | 200 (12%) | 50 (3%) | 85% |
| FF | 234,240 | 15,000 (6%) | 10,000 (4%) | 90% |

If KV260 is NOT available, skip FPGA synthesis entirely and use ARM fallback (ONNX Runtime). Latency will be ~5ms, still safe at golf cart speeds (15 km/h = 4.2 m/s, cart travels 2.1cm in 5ms).

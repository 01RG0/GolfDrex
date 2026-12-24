# Phase 3 — GolfDrex 4-bit QAT

**Exit criterion:** < 1 MB footprint; high agreement on yield and stop scenarios.

## Model Architecture

Start with the smallest that works. Try in order:

### Option A: MLP (simplest, try first)
```python
# Using Brevitas (PyTorch)
import brevitas.nn as qnn

model = nn.Sequential(
    qnn.QuantLinear(128, 256, bias=True, weight_bit_width=4, act_bit_width=4),
    qnn.QuantReLU(bit_width=4),
    qnn.QuantLinear(256, 128, bias=True, weight_bit_width=4, act_bit_width=4),
    qnn.QuantReLU(bit_width=4),
    qnn.QuantLinear(128, 64, bias=True, weight_bit_width=4, act_bit_width=4),
    qnn.QuantReLU(bit_width=4),
)

# Output heads (FP32 for calibration)
action_head = nn.Linear(64, 5)   # softmax → action_choice
risk_head = nn.Linear(64, 4)     # softmax → risk_score
speed_head = nn.Linear(64, 4)    # softmax → speed_cap (0,5,10,15 km/h)
```
Params: ~128*256 + 256*128 + 128*64 ≈ 73K weights → ~36KB at 4-bit. Very small.

### Option B: 1D-CNN (if temporal sequence helps)
Use 1D-CNN over last N=8 timesteps of state vector.
Only worthwhile if cart behavior is strongly history-dependent (not obvious it is).

### Option C: Small TCN (if sequences matter a lot)
Temporal Convolutional Network — overkill for this problem. Skip unless MLP fails.

## Training Setup

```python
# Loss: soft KL divergence from teacher + hard cross-entropy on safety-critical samples
loss = (
    0.7 * F.kl_div(log_probs, teacher_soft_probs, reduction='batchmean')
  + 0.3 * F.cross_entropy(action_logits, hard_labels)
)

# Temperature scaling for soft targets
T = 4.0  # higher T = softer distributions from teacher
teacher_soft_probs = F.softmax(teacher_logits / T, dim=-1)
```

```
Optimizer: Adam, lr=1e-3, weight_decay=1e-4
Batch size: 512
Epochs: 20–50 (early stop on val loss)
Hardware: Any GPU (RTX 3060 or better); CPU training is feasible at this model size
```

## QAT Calibration Steps

1. Train FP32 model first (baseline, 5 epochs)
2. Freeze architecture, enable Brevitas quantization
3. Run calibration pass (1 epoch, no gradient updates) to set quantization ranges
4. QAT fine-tuning (10–20 epochs at lower lr=1e-4)
5. Export to ONNX: `brevitas.export.export_qonnx(model, input_shape=(1, 128))`
6. Verify ONNX output matches PyTorch output within 1% on 1K samples

## FPGA Export (FINN path)

```bash
# Install Finn
pip install finn-core

# Convert ONNX to FINN IR
finn.transformation.streamline(onnx_model)
finn.transformation.fpga_flow(onnx_model, target_fpga="Pynq-Z2")  # or KV260

# Check resource utilization
# Target: < 50% BRAM, < 60% LUT on KV260
```

## ARM Fallback (if FINN fails)

```python
# ONNX Runtime on ARM (Raspberry Pi or Zynq PS)
import onnxruntime as ort
sess = ort.InferenceSession("golfdex.onnx")
output = sess.run(None, {"input": state_vector})[0]
# Latency on Pi 5: ~5ms per inference (safe at golf cart speeds)
```

## Evaluation Checklist

- [ ] FP32 baseline: YIELD_STOP recall > 95% on test set
- [ ] INT4 model: YIELD_STOP recall within 3% of FP32
- [ ] Model size: < 1 MB at 4-bit
- [ ] Calibration: Expected Calibration Error (ECE) < 0.05 on risk_score head
- [ ] Confusion matrix: no CONTINUE predictions in CRITICAL risk scenarios
- [ ] Speed cap: 100% of CRITICAL risk outputs have speed_cap = 0

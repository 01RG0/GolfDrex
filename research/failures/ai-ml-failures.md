# GolfDrex AI/ML Pipeline — Failure Mode Analysis

**Stack:** Brevitas INT4 QAT → FINN FPGA export → GolfDrex 3-head MLP (action / risk / speed)  
**Platform:** Xilinx Kria KV260 (XCK26, 144 BRAM, 117k LUT, 240 DSP)  
**Date:** 2026-12-24

---

## Summary Table

| # | Failure | P(occur) | Severity | Detection | Mitigation | Fallback |
|---|---------|----------|----------|-----------|------------|---------|
| Q1 | QAT loss diverges / NaN (scale collapse) | High | High | Training monitor: loss > 1e4 or isnan | Warmup-then-quantize; clip init; gradient clipping | Resume from last fp32 checkpoint |
| Q2 | Risk head FNR > 1% (safety miss) | Medium | Critical | Offline eval on held-out near-miss set; FNR metric gating | Class-weighted loss; focal loss; oversample EMERGENCY_STOP | Rule-based proximity stop |
| Q3 | Sim-to-real gap (Webots→cart) | High | High | Domain randomisation audit; real-world shadow run | DR + fine-tune on first real laps; sensor calibration loop | Slower speed cap; human escort |
| Q4 | Teacher LLM overconfident (flip rate > 10%) | Medium | High | Per-sample confidence histogram; flip-rate metric | Temperature scaling teacher; agreement filter; label smoothing | Discard uncertain samples |
| Q5 | Physics filter rejects > 20% samples | Medium | Medium | Rejection ratio logged per epoch | Tune filter thresholds; widen tolerance bands | Log and skip; alert human reviewer |
| Q6 | Class imbalance: EMERGENCY_STOP too rare | High | Critical | Per-class sample count; class-balanced accuracy | Synthetic injection; SMOTE on state vector; augment labels | Hard-coded minimum E-STOP frequency check |
| Q7 | Wrong QAT scale factors on deployment | Medium | High | Pre-flight: compare onnxruntime vs FPGA on 100 test vectors | Re-export with explicit scale freeze; version-lock checkpoint | Roll back to previous FPGA bitstream |
| Q8 | INT4 bit_width silently stays INT8 (MRO) | Medium | Medium | Post-export: check ONNX node `input_quantizer` attrs | Explicit `override_pretrained_bit_width=True`; unit test | Reject bitstream if BRAM/LUT count inconsistent |
| F1 | `export_qonnx` malformed ONNX graph | Medium | High | ONNX checker + onnxruntime inference test on export | Pin brevitas + finn-base versions; CI export smoke test | Do not deploy; retrain/re-export |
| F2 | FINN `Streamline()` fails on multi-head concat | Medium | High | FINN log grep for `StreamlineError`; CI check | Insert explicit split before concat; manual tidy | Merge heads post-AXI in PS-side code |
| F3 | Timing failure at 100 MHz synthesis | Medium | Medium | Vivado timing report; WNS < 0 | Reduce MLP depth; use 50 or 75 MHz target; pipeline insert | Clock down to 50 MHz with throughput reduction |
| F4 | BRAM overflow (> 144 on XCK26) | Medium | High | Vivado resource report pre-flash | Reduce activation width; prune network; use LUTRAM for small arrays | Smaller 2-head network or PS-side inference |
| F5 | AXI DMA corrupts state vector (misalign) | Medium | Critical | CRC/checksum on each DMA frame; mismatch counter | Align input buffer to 64-byte boundary; use `sg_tablesize=1` | Halt cart; require manual restart |
| F6 | FPGA returns all-zeros / all-ones | Low-Med | Critical | Output stuck detector (variance = 0 over 10 cycles) | Power-on self-test vector; watchdog reset IP | Halt cart; rule-based fallback |
| F7 | DMA latency spike → stale inference | Medium | High | Timestamp each DMA + inference pair; age check | Double-buffer DMA; deadline miss counter | Use last safe action; decay to SLOW |
| R1 | Outputs stuck in one class (distribution shift) | Medium | High | Sliding-window entropy < threshold alert | Online normalisation update; deploy-time statistics | Switch to rule-based for N consecutive stuck cycles |
| R2 | Confidence calibration degrades (rain/lighting) | Medium | Medium | ECE metric on sensor-tagged validation set | Temperature calibration per lighting bucket; platt scaling | Widen safety margins; lower speed cap |
| R3 | Wrong scaler on deployment (normalisation) | High | High | Pre-flight: compare mean/std of live data vs saved scaler | Save scaler alongside checkpoint; version-lock in deployment bundle | Halt and refuse to start if scaler mismatch detected |
| R4 | Action head outputs CONTINUE at 2 m obstacle | Low-Med | Critical | Shadow-mode: compare to ultrasonic/lidar hard rule | Add explicit obstacle proximity feature; re-weight training | Ultrasonic/lidar hard stop at 2 m overrides AI output |
| R5 | Speed cap always at max (risk head not feeding back) | Medium | High | Speed output distribution audit; check risk→speed coupling | Verify multi-head concat wiring pre-FINN; integration test | Cap speed at 5 km/h in software layer |

---

## 1. QAT Training Failures

### Q1 — Loss Diverges / NaN During QAT (Quantizer Scale Collapse)

**Mechanism.** Brevitas learns per-channel or per-tensor scale factors (via `ParametrizedBrevitasQuantizer`). During the first few QAT epochs the gradient of the straight-through estimator (STE) is unbounded above the clipping range. If the initialised scale is too large, activations sit entirely outside the quantization grid → all gradients are clipped to 0 → the scale parameter never updates → loss explodes or goes NaN.

**Triggering conditions:**
- Learning rate too high at QAT switch-on
- `restrict_scaling_type=POWER_OF_TWO` with a bad initial scale
- Using `QuantReLU` after a BatchNorm that hasn't converged

**Detection:**
```python
# In training loop
assert not torch.isnan(loss), "NaN loss detected"
assert loss.item() < 1e4, f"Loss exploded: {loss.item()}"
# Log scale factors each epoch
for name, m in model.named_modules():
    if hasattr(m, 'quant_weight_scale'):
        wandb.log({f"scale/{name}": m.quant_weight_scale().item()})
```

**Mitigation:**
1. Train fp32 to convergence first; freeze BN stats before switching to QAT.
2. Use `lr_scheduler` with 10-epoch QAT warmup at 10× lower LR.
3. `torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)` throughout QAT.
4. `QuantIdentity` with `restrict_scaling_type=FP` for first QAT epoch, then switch to INT4.

**Fallback:** Keep a fp32 checkpoint. If QAT collapses within 5 epochs, resume fp32 and retry with smaller LR.

---

### Q2 — Risk Head False Negative Rate > 1%

**Why it is critical.** A false negative on the risk head means the cart does not trigger EMERGENCY_STOP when it should. At 15 km/h stopping distance on grass is ~3–4 m. Even 0.5% FNR at 10 Hz inference = one missed stop per ~200 seconds of operation.

**Mechanism.** INT4 quantization (16 representable values) compresses the risk head's output logits. Near-decision-boundary samples cluster around the same 2–3 INT4 codes. Rounding errors push borderline positive samples below threshold.

**Detection:**
- Maintain a held-out near-miss dataset (obstacles at 1–4 m, all labelled EMERGENCY_STOP).
- Gate training: refuse to export FINN bitstream if `risk_fnr_on_holdout > 0.01`.
- Shadow-mode on first real-world run: log every prediction vs ultrasonic ground truth.

**Mitigation:**
1. Focal loss on risk head: `alpha=0.75, gamma=2.0` to penalise false negatives harder.
2. Asymmetric threshold: set EMERGENCY_STOP threshold at logit 0.3 instead of 0.5.
3. If INT4 is insufficient precision for risk head, use INT8 for that head only (mixed precision in Brevitas via per-module `bit_width`).

**Fallback:** Ultrasonic/lidar hard stop at 2 m is always active, independent of AI output. AI risk head is advisory on top of this floor.

---

### Q3 — Sim-to-Real Gap (Webots → Real Cart)

**Mechanism.** Webots provides perfect sensor readings: no noise, no latency jitter, idealized physics. The real cart has:
- IMU noise ±0.05 g
- GPS dropout at ~1 Hz in tree cover
- Wheel slip on wet grass (Webots ground model is rigid)
- Lighting variation that changes camera-derived features

The GolfDrex state vector learns to rely on implicitly noiseless features. On first real deployment the input distribution is OOD from day one.

**Detection:**
- Log KL divergence between sim and real state vector distributions during first real-world run.
- If any feature's real-world mean is > 2σ from sim mean → alert.

**Mitigation:**
1. Domain randomisation in Webots: add configurable noise to all sensors before features enter the state vector.
2. First real-world runs: shadow mode only (AI runs but human drives); collect 1 hour of real data.
3. Fine-tune for 10 epochs on real data with frozen FINN export; re-export.
4. Normalise IMU/GPS features using a 60-second running statistics window on boot.

**Fallback:** Restrict to 5 km/h and require human follow-vehicle for first 5 real-world hours.

---

### Q4 — Teacher LLM Labels Are Overconfident (Flip Rate > 10%)

**Mechanism.** The teacher LLM (GPT-4-class model) is prompted with a state description and asked to label the action. LLMs are known to be systematically overconfident at classification boundaries. If the same state vector, re-prompted with minor paraphrase, produces a different label more than 10% of the time, the student is learning noise.

**Detection:**
```python
# Double-label each sample with two independently prompted calls
flip_rate = sum(1 for a, b in zip(labels_a, labels_b) if a != b) / len(labels_a)
assert flip_rate < 0.10, f"Teacher flip rate {flip_rate:.2%} exceeds threshold"
```

**Mitigation:**
1. Chain-of-thought prompting forces the LLM to reason step-by-step; reduces overconfidence.
2. Ensemble two LLM calls per sample; discard samples where they disagree.
3. Add `temperature=0.0` for reproducibility; then use `temperature=1.0` for a second pass to detect uncertainty.
4. Label smoothing `ε=0.1` on student training to reduce gradient impact of hard labels.

---

### Q5 — Physics Filter Rejects > 20% of Samples

**Mechanism.** A physics-based post-filter checks that teacher-labelled actions are kinematically feasible (e.g., SHARP_LEFT is not feasible at 20 km/h on a 5 m radius turn). If the threshold is too tight, it rejects valid edge-case samples; too loose, it lets through bad labels.

**Detection:** Log rejection ratio per epoch and per action class. Alert if total rejection > 20% or if any single class loses > 40% of its samples.

**Mitigation:**
1. Log rejected samples with rejection reason; audit 50 random rejects manually.
2. Tune per-class thresholds separately (EMERGENCY_STOP has different physics than SLOW).
3. Soft filter: assign sample weight 0.1 instead of full rejection for borderline cases.

---

### Q6 — Class Imbalance: EMERGENCY_STOP Too Rare

**Mechanism.** In normal golf cart operation, EMERGENCY_STOP events are rare (~0.1% of frames). The network learns to never predict it, achieving 99.9% accuracy while failing at the most safety-critical class.

**Detection:** Per-class accuracy and F1 at end of each epoch. Alert if `f1_emergency_stop < 0.90`.

**Mitigation:**
1. Synthetic injection: randomly place obstacle objects in Webots sim at EMERGENCY_STOP ranges; collect dedicated episodes.
2. Set minimum EMERGENCY_STOP representation: at least 5% of each training batch.
3. SMOTE on state vector features for the EMERGENCY_STOP class.
4. Per-class loss weight: `weight[EMERGENCY_STOP] = N_total / (N_classes * N_emergency_stop)`.

---

### Q7 — QAT Calibration Produces Wrong Scale Factors After Deployment

**Mechanism.** Brevitas calibration mode (`model.eval()` + calibration pass) computes scale factors from the calibration dataset. If the calibration dataset distribution differs from deployment data (e.g., calibrated on sim, deployed on real), scale factors are wrong. Consequence: activations exceed the INT4 range → clipped → accuracy degradation silently.

**Detection:**
```python
# Pre-flight check: run 100 test vectors through onnxruntime and FPGA
# Compare outputs; flag if cosine similarity < 0.98
delta = np.abs(onnx_out - fpga_out).max()
assert delta < 0.05, f"Scale mismatch: max delta {delta}"
```

**Mitigation:**
1. Calibrate on a dataset that includes both sim and a small amount of real-world data.
2. Freeze scale factors (`requires_grad=False`) before FINN export.
3. Version-lock the calibration checkpoint to the bitstream in a manifest file.

---

### Q8 — INT4 `bit_width` Override Silently Fails (MRO Resolution)

**Mechanism.** Brevitas uses Python MRO (method resolution order) for quantizer composition. If a custom `QuantConv2d` subclass overrides `bit_width` but the base class `_internal_quantizer` wins via MRO, the override is silently ignored and INT8 is used. The model trains fine (INT8 is better precision) but FINN export expects INT4 paths and either fails or generates a larger network.

**Detection:**
```python
# Post-init self-test
for name, m in model.named_modules():
    if hasattr(m, 'quant_weight_bit_width'):
        bw = m.quant_weight_bit_width()
        assert bw == 4, f"Module {name} has bit_width {bw}, expected 4"
```

**Mitigation:**
1. Always pass `bit_width=4` explicitly to every quantizer; do not rely on class-level defaults.
2. Use `override_pretrained_bit_width=True` in `QuantConv1d`/`QuantLinear` constructors.
3. Add a CI test that constructs the model and asserts all quantizers report 4-bit.

---

## 2. FINN Export / Deploy Failures

### F1 — `export_qonnx` Produces Malformed ONNX Graph

**Mechanism.** `brevitas.export.export_qonnx` traces the model with `torch.jit.trace`. Tracing only captures the path taken by the example input; branches not exercised (e.g., training-only dropout, batch norm track_running_stats divergence) are either missing or wrong. Resulting ONNX may have:
- Missing initializers for quantizer scales
- Disconnected nodes from skipped branches
- Dynamic shapes recorded as static (batch_size=1 hardcoded)

**Detection:**
```python
import onnx, onnxruntime
model_onnx = onnx.load("golfdex.onnx")
onnx.checker.check_model(model_onnx)  # structural check
sess = onnxruntime.InferenceSession("golfdex.onnx")
out = sess.run(None, {"input": test_vector})  # execution check
```

**Mitigation:**
1. Set `model.eval()` and disable dropout before export.
2. Run `export_qonnx` with `opset_version=11` (FINN's tested opset).
3. Pin `brevitas==0.10.x` and `onnx==1.14.x` in `requirements.txt`; never upgrade without re-testing.
4. Add export smoke test to CI: build → export → onnxruntime check → compare output to fp32 reference.

---

### F2 — FINN `Streamline()` Fails on Multi-Head Concat Shim

**Mechanism.** GolfDrex has three output heads (action, risk, speed) that share a trunk. FINN's `Streamline()` transformation expects a single linear graph. When it encounters the fork/concat pattern at the head junction, it may:
- Fail with `StreamlineError: cannot absorb BatchNorm into multi-output node`
- Silently produce incorrect folded scale factors (batch norm folded into wrong branch)

**Detection:** Run `finn.transformation.streamline.Streamline()` in isolation and check log output for warnings. Run before full synthesis.

**Mitigation:**
1. Restructure the model for FINN export: split into trunk + three separate export paths, merge outputs in PS-side code after AXI transfer.
2. Alternatively, use a single linear head and demux action/risk/speed from fixed output positions.
3. Use FINN's `CustomOp` interface to annotate the split node as passthrough.

**Fallback:** If FINN cannot handle the multi-head structure, run inference in PS (ARM core) using onnxruntime-lite. Latency increases to ~5 ms (still < 100 ms decision budget).

---

### F3 — FINN Synthesis Fails Timing at 100 MHz

**Mechanism.** The critical path in FINN-generated HLS IP is typically through the matrix-vector unit (MVU) or threshold logic. INT4 gives narrower datapaths, but the XCK26's routing delay at 100 MHz can still be exceeded if the MLP is deep (> 4 layers) or wide (> 256 neurons per layer).

**Indicators:**
- Vivado: `Timing Summary: WNS = -0.8 ns` (negative slack = timing violation)
- FINN synthesis log: `CRITICAL WARNING: timing not met`

**Mitigation:**
1. Target 75 MHz initially; 100 MHz is aggressive for a first synthesis.
2. Pipeline the AXI-Stream datapath: add `ap_ctrl_chain` between HLS stages.
3. Reduce MLP width: 128 neurons per layer is typically sufficient for the 20–30 feature state vector.
4. If still failing: partition trunk and heads into separate IPs on separate clock domains.

---

### F4 — FINN IP Uses More BRAM Than Available (144 on XCK26)

**Mechanism.** FINN implements weight memories as BRAMs by default. For an MLP with 3 layers × 256 neurons × INT4 weights, estimated BRAM usage is ~20–40 BRAMs. This is well within budget; risk increases if activation widths are wider than INT4 (INT8 activations use 2× BRAM).

**Detection:** Vivado resource report post-synthesis. Alert if BRAM > 100 (leaves headroom for DMA and other IP).

**Mitigation:**
1. Force INT4 activations everywhere; avoid mixed INT8 activations unless safety-critical (see Q2 exception).
2. Use `finn.transformation.fpgadataflow.SetFoldingConfig` to increase folding factor (compute reuse), trading latency for resource use.
3. For small FC layers (< 64 neurons), FINN can use LUTRAM instead of BRAM: set `mem_mode="decoupled"` with `ram_style="distributed"`.

---

### F5 — AXI DMA Transfer Corrupts State Vector (Misaligned Read)

**Mechanism.** The state vector is a float32 or INT8 array passed from PS (ARM) to PL (FINN IP) via AXI DMA. If the source buffer is not 64-byte aligned (AXI4 burst requirement), or if the DMA descriptor chain has an off-by-one in `length`, partial cache line transfers corrupt the last 1–4 features of the state vector.

**Consequence:** Wrong features silently produce plausible-looking outputs (the network is robust to some feature corruption, so it won't obviously fail).

**Detection:**
```python
# DMA integrity check
CHECKSUM_IDX = -1  # last element of state vector
state_vector[-1] = sum(state_vector[:-1]) & 0xFFFF  # 16-bit checksum
# On PS side after DMA transfer back: verify
assert reconstructed_checksum == expected_checksum
```

**Mitigation:**
1. Allocate DMA buffers with `np.zeros(N, dtype=np.float32)` and `ctypes.c_float * N` with `__attribute__((aligned(64)))` in C.
2. Use pynq's `allocate()` which handles alignment automatically.
3. Set `dma.sendchannel.transfer_max = 1` to disable scatter-gather for the state vector (it's small enough for single-shot).

---

### F6 — FPGA Returns All-Zeros / All-Ones (Stuck at Initialization)

**Mechanism.** Known FINN deployment bug: if the AXI-Stream TLAST signal is not asserted correctly at the end of the input frame, the streaming IP stalls waiting for more data. Output FIFO never drains → all-zeros output forever. Alternatively, an incorrect bitstream (from failed partial reconfiguration) may load with weights all-zero.

**Detection:**
```python
# Stuck-output watchdog
output_history = collections.deque(maxlen=10)
output_history.append(raw_output)
if len(output_history) == 10 and np.var(list(output_history)) < 1e-6:
    raise RuntimeError("FPGA output stuck — triggering fallback")
```

**Mitigation:**
1. Always assert TLAST on the last byte of each state vector DMA transfer.
2. Power-on self-test: send a known vector, verify expected output before entering operational mode.
3. Watchdog hardware: Zynq PS AXI timeout register triggers interrupt if PL doesn't respond within 50 ms.

**Fallback:** Reset FPGA IP via `dma.reset()` → retry once → if still stuck, switch to PS-side onnxruntime inference.

---

### F7 — DMA Latency Spike Causes Stale Inference

**Mechanism.** Under PS load (Linux scheduler, GC, logging), DMA transfers to PL can spike from ~0.5 ms to >50 ms. If the control loop doesn't check the timestamp of the inference result, it may apply a decision based on sensor data that is 500 ms stale. At 15 km/h, the cart moves 2 m in 500 ms.

**Detection:**
```python
MAX_INFERENCE_AGE_MS = 100  # max acceptable staleness
inference_ts = time.monotonic()
# ... DMA + FPGA inference ...
result_ts = time.monotonic()
if (result_ts - inference_ts) * 1000 > MAX_INFERENCE_AGE_MS:
    staleness_counter += 1
    action = last_safe_action  # do not apply stale decision
```

**Mitigation:**
1. Double-buffer DMA: prepare next state vector while FPGA processes current one.
2. Run DMA in a real-time thread (SCHED_FIFO priority 50) to reduce scheduler jitter.
3. Set a hard deadline: if inference takes > 100 ms, discard and apply "safe coast" action.

---

## 3. Runtime AI Failures

### R1 — Outputs Stuck in One Class After Feature Distribution Shift

**Mechanism.** After deployment to a new course (different grass, elevation, obstacles), the state vector distribution shifts. If the shift is large enough, all inputs fall into the same INT4 bin after normalization → model always predicts the same class (usually CONTINUE). This is a silent failure: the cart keeps moving when it should stop.

**Detection:**
```python
# Sliding-window entropy monitor (10-second window at 10 Hz = 100 samples)
from scipy.stats import entropy
recent_actions = collections.deque(maxlen=100)
recent_actions.append(action_index)
action_entropy = entropy(np.bincount(list(recent_actions), minlength=N_CLASSES))
if action_entropy < 0.1:  # effectively always same class
    alert("Action head stuck — distribution shift suspected")
```

**Mitigation:**
1. Online normalisation: update running mean/std on the fly with exponential moving average (α=0.001).
2. Deploy-time statistics check: compare first 60 s of live feature statistics to saved deployment baseline.
3. If entropy stays low for > 30 s, switch to conservative rule-based mode.

---

### R2 — Confidence Calibration Degrades in Rain / Different Lighting

**Mechanism.** Camera-derived features (if any) change dramatically in rain; non-camera features (IMU, GPS) are unaffected. The model's calibrated confidence was measured under dry conditions. Under rain, the model may output high-confidence CONTINUE even when obstacle detection (camera-based) is unreliable.

**Detection:**
- Expected Calibration Error (ECE) computed on a test set tagged by weather condition.
- Real-time: if camera confidence < threshold, increase safety margins regardless of AI output.

**Mitigation:**
1. Platt scaling or temperature scaling calibrated separately for each lighting/weather bucket.
2. Add a weather/lighting context feature to the state vector so the model can self-adjust.
3. Fallback: in rain or low-light, reduce speed cap by 50% irrespective of AI output.

---

### R3 — Wrong Scaler on Deployment (Normalisation Mismatch)

**Mechanism.** The state vector is normalised by a `sklearn.preprocessing.StandardScaler` (or similar) fitted on training data. If the deployment bundle uses a different scaler (e.g., re-fitted on a subset, or the wrong version), every feature is offset. This is one of the most common and silent deployment bugs.

**Detection:**
- Pre-flight check: load scaler, apply to a known reference state vector, compare to expected output.
- Hash the scaler parameters and embed in the FPGA bitstream manifest; refuse to run if hash doesn't match.

**Mitigation:**
1. Save scaler alongside model checkpoint with the same version tag: `scaler_v{checkpoint_id}.pkl`.
2. Deployment bundle validation script: load model + scaler + reference input → assert reference output matches.
3. Never refit scaler without also retraining and re-exporting the model.

---

### R4 — Action Head Outputs CONTINUE When Obstacle Is at 2 m

**Mechanism.** The action head may output CONTINUE even when an obstacle is very close if:
- The obstacle distance feature is not prominent enough in the state vector
- INT4 quantization collapses the near-boundary region between SLOW and EMERGENCY_STOP
- The training distribution had very few 2 m obstacle samples (see Q6)

This is the most dangerous single-point failure.

**Detection:**
- Shadow mode: run rule-based sensor check in parallel; log every disagreement.
- Alert if `rule_based_says_stop AND ai_says_continue` more than 3 times per hour.

**Mitigation:**
1. Explicit obstacle proximity feature: include raw ultrasonic distance (not just a binned feature) in state vector.
2. Hard rule layer above AI output: `if ultrasonic_distance_m < 2.5: override_to_emergency_stop()`.
3. Train with dedicated 2 m obstacle scenarios (see Q6).

**Fallback:** Ultrasonic hard stop at 2 m is a system-level guarantee. This is non-negotiable and must exist independent of the AI stack.

---

### R5 — Speed Cap Output Always at Maximum (Risk Head Not Feeding Back)

**Mechanism.** In GolfDrex, the speed head is intended to be conditioned on the risk head's output — high risk should reduce speed. If the multi-head concat wiring is wrong (e.g., risk head output is excluded from the speed head's input features after FINN export), the speed head operates without risk context and defaults to max speed.

**Detection:**
- Integration test: construct a high-risk input; assert speed head output < 0.5 of max.
- Post-FINN export: verify ONNX graph shows risk head output feeding into speed head input.

**Mitigation:**
1. Explicit wiring test in `tests/test_model_integration.py`.
2. After FINN export, trace the ONNX graph programmatically and assert the dependency edge exists.
3. Software cap: PS-side code clamps speed to 5 km/h regardless of AI output during first 10 hours of real-world operation.

---

## 4. Fallback Strategies

### 4.1 Safest Rule-Based Fallback When GolfDrex Fails

A safe fallback must be **simple, verifiable, and conservative**. No ML.

```
IF any of the following:
  - FPGA output stuck (variance = 0 over 10 cycles)
  - DMA staleness > 100 ms
  - Action entropy < 0.1 for > 30 s
  - Scaler hash mismatch on boot
  - Any sensor read fails for > 500 ms
THEN:
  1. Set speed = 0 (apply brakes)
  2. Set steering = centre
  3. Hold for 3 seconds
  4. If obstacle clear (ultrasonic > 5 m AND lidar clear): resume at 3 km/h
  5. Log event with timestamp and trigger human alert
  6. Require manual reset before returning to AI-driven mode
```

This covers the fail-safe case without requiring any AI component.

**Speed tiers for degraded modes:**

| Mode | Max Speed | Steering |
|------|-----------|---------|
| Normal (AI healthy) | 15 km/h | AI-controlled |
| AI degraded (entropy warning) | 5 km/h | AI-controlled |
| AI fallback (stuck/stale) | 0 → 3 km/h | Rule-based only |
| Emergency stop | 0 | Brakes engaged |

---

### 4.2 Runtime AI Failure Detection via Output Entropy Monitoring

**Three complementary signals:**

**1. Action entropy (class distribution)**
```python
# Window: 100 inference steps (~10 s at 10 Hz)
p = np.bincount(action_window, minlength=N_CLASSES) / len(action_window)
H = -np.sum(p * np.log(p + 1e-9))
# Alert if H < 0.5 nats (too concentrated) OR H ≈ log(N_CLASSES) (too uniform/random)
```

**2. Softmax confidence monitoring**
```python
# If model outputs logits/probabilities (not just argmax):
max_conf = np.max(softmax(logits))
# Alert if max_conf < 0.4 (uncertain) or always > 0.99 (overconfident/stuck)
```

**3. Feature novelty score**
```python
# Mahalanobis distance from training distribution mean
# Precompute: mu, Sigma_inv from training set
delta = state_vector - mu
maha = np.sqrt(delta @ Sigma_inv @ delta)
# Alert if maha > 3.0 (input is OOD)
```

All three are cheap to compute on the PS ARM core in < 0.1 ms. Log them continuously. Trip any fallback logic when two of three exceed thresholds simultaneously (reduces false positives).

---

### 4.3 Online Recalibration vs Full Retrain

| Approach | When to use | Cost | Risk |
|----------|-------------|------|------|
| Temperature recalibration | Confidence scores drifted but accuracy OK | Low (10 min) | Low |
| Scaler update (new statistics) | Feature distribution shifted (new course) | Low (collect 10 min data) | Medium — must re-validate |
| Fine-tune on new data | Accuracy degraded but architecture OK | Medium (1–2 hours) | Medium — overfit risk |
| Full retrain | Architecture change, new action classes, major failure | High (days) | High — start over |
| New FINN bitstream | Any weight change | Medium (1–4 hours synthesis) | Low if tested |

**Decision rule:**
- If FNR on risk head > 1%: **always full retrain** (do not fine-tune safety-critical behaviour).
- If accuracy on non-safety classes drops > 10%: fine-tune is acceptable.
- If only confidence calibration drifts: temperature recalibration is sufficient.

---

## 5. Pre-Deployment Checklist

```
[ ] Model: QAT loss < 0.5, risk head FNR < 0.5% on holdout
[ ] Bits: all quantizers confirmed INT4 (automated test)
[ ] Export: ONNX checker passes, onnxruntime inference matches fp32 within 2%
[ ] FINN: Streamline() clean log, timing WNS >= 0, BRAM <= 100
[ ] DMA: alignment confirmed, TLAST wiring verified, power-on self-test passes
[ ] Scaler: hash stored in manifest, pre-flight check passes
[ ] Multi-head: risk→speed dependency verified in ONNX graph
[ ] Stuck detector: tested by injecting constant output
[ ] Entropy monitor: tested by injecting single-class output sequence
[ ] Fallback: tested by killing FPGA DMA channel; cart stops within 3 s
[ ] Hard stop: ultrasonic 2 m override tested independently of AI stack
[ ] Shadow mode: first real-world run in shadow mode; disagreement rate < 5%
```

---

## 6. Known Unknowns / Open Questions

1. **FINN multi-head support:** The FINN project (as of 2024) has limited documentation on multi-output networks. The recommended workaround (single output, PS-side demux) adds latency but is reliable. Revisit when FINN 0.9+ is stable.
2. **INT4 precision for risk head:** May be insufficient. If shadow-mode data shows risk FNR > 0.5%, upgrade risk head to INT6 or INT8 (Brevitas supports arbitrary bit widths).
3. **DMA latency on loaded PS core:** Under full Linux load (logging, WiFi, GPS daemon), DMA jitter is unknown. Measure in-situ before first real-world run.
4. **Webots physics fidelity:** Grass deformation, wheel slip, and slope physics in Webots are approximations. The sim-to-real gap for a golf cart on a real course is likely larger than for a wheeled robot on flat ground. Budget significant fine-tuning time.

---

*Document generated: 2026-12-24. Version: 1.0. Update after each major pipeline change.*

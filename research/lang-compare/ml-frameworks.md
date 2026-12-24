# ML Framework Comparison — GolfDrex FPGA Deployment

**Project:** GolfDrex autonomous golf cart — 75K param MLP with INT4 QAT  
**Target:** AMD Kria KV260 (Zynq UltraScale+ MPSoC, PL + ARM PS)  
**Deployment path:** 4-bit QAT training → ONNX export → FPGA bitstream (via FINN or hls4ml)  
**Research date:** 2026-12-24  
**Prior research incorporated:** `gap-01-brevitas-api.md`, `gap-05-finn-multihead-fallback.md`,
`02-golfdex-model-qat.md`

---

## 1. Scope of Comparison

The GolfDrex model is a 3-head MLP:
```
Input [B, 128] → Linear(128,256) → BN → ReLU
               → Linear(256,128) → BN → ReLU
               → Linear(128,64)  → BN → ReLU
               → head_action: Linear(64,5)   [5-class discrete action]
               → head_risk:   Linear(64,4)   [4-level risk score]
               → head_speed:  Linear(64,6)   [6-level speed cap]
```
~75–83K parameters, all weights and activations at INT4 (4-bit quantization-aware training).

**Firm constraints:**
- INT4 weights and activations (not INT8 fallback) on the PL (FPGA fabric)
- KV260 PL must run the model; ARM PS is for host coordination only
- Multi-head (3 outputs) must be supported
- Target latency: < 5 ms per inference (20 Hz minimum; 100 Hz target)

---

## 2. Training Framework Comparison

### 2.1 PyTorch + Brevitas ★ CURRENT CHOICE

**What it is:** PyTorch with Brevitas (AMD/Xilinx) providing quantization-aware layers
(`QuantLinear`, `QuantReLU`, `QuantIdentity`) that emit QONNX for FINN.

**INT4 support:** Native. Brevitas was designed for sub-8-bit QAT. The quantizers emit
exact 4-bit symmetric fixed-point tensors. FINN consumes QONNX directly.

**Export path:** `brevitas.export.export_qonnx` → `golfdex.onnx` → FINN compiler.

**Multi-head:** Requires the concat-wrapper workaround for FINN export (see §4.1 below).
hls4ml accepts multi-output ONNX natively, so this is only a FINN constraint.

**Known API issues (from gap-01-brevitas-api.md):**
- `Int4WeightPerTensorFixedPoint` and `Int4ActPerTensorFixedPoint` do **not exist** in any
  Brevitas release. Must define custom classes from base mixins:

  ```python
  from brevitas.quant.base import (NarrowIntQuant, IntQuant,
      MaxStatsScaling, ParamFromRuntimePercentileScaling, PerTensorPoTScaling8bit)
  from brevitas.quant.solver import WeightQuantSolver, ActQuantSolver

  class W4(NarrowIntQuant, MaxStatsScaling, PerTensorPoTScaling8bit, WeightQuantSolver):
      bit_width = 4

  class A4(IntQuant, ParamFromRuntimePercentileScaling, PerTensorPoTScaling8bit, ActQuantSolver):
      bit_width = 4
  ```

- `export_brevitas_onnx` removed in v0.11.0 — use `export_qonnx` (confirmed ≥ v0.9.0).
- PyTorch ≥ 2.9 uses dynamo exporter automatically; call syntax unchanged.

**Training stability (75K param MLP):**
- PyTorch QAT with Brevitas at INT4 on a small MLP is well-understood. The main risk is
  aggressive quantization collapsing early-layer activations. Mitigations: (1) start with
  INT8 for 5–10 epochs, then anneal to INT4; (2) use `NarrowIntQuant` (symmetric, narrow
  range) for weights; (3) use `ParamFromRuntimePercentileScaling` (learned scale) for
  activations.
- For a 75K param model: expect 50–200 epochs; INT4 typically costs 1–3% accuracy vs FP32
  for classification heads on tabular-like inputs.

**Knowledge distillation:** Standard PyTorch KD — teacher outputs passed to a custom loss.
No Brevitas-specific integration needed; KD loss runs in full precision, quantized student
generates its logits via its INT4 forward pass.

**Maintenance:** Active (AMD/Xilinx). Last release ≥ v0.13.0. AMD is the primary customer of
its own toolchain (FINN depends on Brevitas). Not going abandoned.

**KV260 / Zynq examples exist:** Yes. FINN's BNN-PYNQ and ResNet examples target Pynq-Z2 and
Alveo; KV260 is the successor Kria board. The FINN KV260 Starter Kit support was added in
FINN ≥ 0.9 (pynqZ2 → kv260 target). Official Xilinx GitHub has `finn-examples` targeting
Kria boards.

**Learning curve:** High. Brevitas API is not well-documented for edge cases. Mixin composition
(as shown above) is the real API — the documented convenience classes are incomplete for INT4.
FINN's compiler pipeline (streamline → HLS → stitching → synthesis) requires familiarity
with ONNX graph transforms and Vivado.

**Verdict:** Best path to production on KV260, but the steepest climb.

---

### 2.2 TensorFlow/Keras + QKeras

**What it is:** Google's TensorFlow with QKeras (hls4ml team) providing quantized Keras
layers (`QDense`, `QActivation`, `quantized_bits(4, 0, alpha=1)`).

**INT4 support:** Yes. QKeras uses `quantized_bits(bits, integer_bits, symmetric)` — setting
`quantized_bits(4, 0, alpha=1)` gives symmetric INT4. This is the native approach for hls4ml.

**Export path:** `hls4ml.converters.convert_from_keras_model` → Vivado HLS C++ project →
Vivado synthesis → `.bit` bitstream.

**Multi-head:** Native, zero extra work. `model = keras.Model(inputs=inp, outputs=[action,
risk, speed])` works directly with hls4ml. The converter generates separate C++ arrays for
each output and exposes them as separate AXI-Lite ports. (Confirmed in gap-05-finn-multihead-fallback.md.)

**Training stability (75K param MLP):**
- Keras's QAT is stable. QKeras integrates smoothly with standard Keras training loops.
- INT4 stability is similar to Brevitas: annealing schedule helps.
- BatchNorm fusion is automatic in Keras (via `model.layers`, not via manual export scripts).

**Knowledge distillation:** Standard Keras custom loss. No framework-specific hurdle.

**Maintenance:** hls4ml is maintained by CERN/FNAL/Google/MIT (particle physics HEP community).
Active, with regular FastML conference presentations. QKeras is part of hls4ml ecosystem.
Less AMD-specific investment than Brevitas, but broader physics/HEP user base.

**KV260 / Zynq examples:** hls4ml has VivadoAccelerator backend that targets Zynq parts.
The `part` kwarg accepts `"xck26-sfvc784-2LV-c"` (KV260 PL die). Official hls4ml examples
include Zynq ZCU102 and similar boards; KV260 uses same fabric family.

**Learning curve:** Medium. Keras is the most familiar framework for most ML practitioners.
hls4ml's converter is higher-level than FINN — it generates C++ HLS directly without a
custom compiler pipeline. The tradeoff: less control over the resulting dataflow.

**Verdict:** Easier path, especially for multi-head. The HLS output is a function-call model
(input → compute → output per clock bundle), not streaming dataflow — this means higher
latency per call vs FINN's pipeline but simpler integration.

---

### 2.3 JAX + Flax

**What it is:** Google's JAX (functional, JIT-compiled, XLA backend) with Flax (neural net
library) or Equinox. Excellent for research; terrible for FPGA deployment.

**INT4 support:** No native QAT quantization library for FPGA export. JAX's `jax.lax.integer_pow`
and custom quantization functions exist, but there is no FINN-compatible or hls4ml-compatible
export path from JAX.

**Export path:** None to FPGA. The only route would be: JAX → ONNX export (via `jax2onnx` or
manual StableHLO → ONNX conversion) → then hope FINN/hls4ml accept the resulting graph. In
practice this path is untested for quantized models and has high failure probability.

**Multi-head:** Trivially supported in Flax (return a dict or tuple). But irrelevant given no
FPGA export path.

**What JAX offers for this project size:**
- `jax.vmap` for fast batched simulation if doing RL training — marginal benefit for 75K params.
- `jax.jit` compilation gives faster CPU/GPU training than PyTorch for small models with
  frequent recompilation, but the difference is not material at 75K params.
- Shareable functional model structure for researchers.

**Verdict: Skip.** JAX adds no value over PyTorch for this model size, and has no FPGA exit.
If the team switches to a research-only posture (simulation, no FPGA), JAX becomes viable,
but that is not the stated goal.

---

### 2.4 TensorFlow Lite (Post-training quantization)

**What it is:** TensorFlow's mobile/edge runtime. PTQ (post-training quantization) to INT8
using representative dataset. No INT4 weight support in the standard converter.

**INT4 support:** No. TFLite's `tf.lite.TFLiteConverter` supports `INT8` and `FLOAT16` via
PTQ. INT4 is not in the stable TFLite API as of 2024.

**Export path:** `.tflite` → ARM Cortex-A (PS side of KV260). This is a PS-side software
deployment, not PL (FPGA fabric) deployment.

**FPGA deployment:** None. TFLite runs on ARM CPU only.

**Verdict: Skip.** Does not solve the problem. Would run on the KV260 ARM PS at ~1–5 ms,
but that uses the CPU not the FPGA. Useful only as a fallback for Raspberry Pi / Jetson-class
devices, not for FPGA fabric acceleration.

---

### 2.5 PyTorch + torch.quantization (native)

**What it is:** PyTorch's built-in QAT via `torch.quantization.prepare_qat` / `convert`.

**INT4 support:** No. `torch.quantization` and `torch.ao.quantization` only support INT8
(`qint8`) and `float16`. There is no INT4 (`qint4`) dtype in PyTorch's quantization API as
of 2024. `torch.float8_e4m3fn` and similar were added for LLMs but are not INT4 and have
no FINN consumer.

**FINN export:** No. The resulting quantized model uses PyTorch's quantized operators
(`quantized::linear`), which are not in the QONNX spec that FINN consumes.

**Verdict: Skip.** Wrong tool for sub-8-bit and FPGA export. Use Brevitas instead.

---

## 3. Training Frameworks — Summary Table

| Framework | INT4 native | FINN export | hls4ml export | Multi-head | KD support | Maintenance | KV260 examples | Learning curve |
|-----------|-------------|-------------|---------------|------------|------------|-------------|----------------|----------------|
| **PyTorch + Brevitas** | ✓ native | ✓ (concat workaround) | via ONNX | workaround req. | ✓ standard | Active (AMD) | ✓ FINN examples | High |
| **TF/Keras + QKeras** | ✓ native | ✗ no native path | ✓ native | ✓ native | ✓ standard | Active (CERN/HEP) | ✓ Zynq backends | Medium |
| **JAX + Flax** | ✗ no FPGA path | ✗ | ✗ | ✓ | ✓ | Active (Google) | ✗ | Medium–High |
| **TFLite PTQ** | ✗ INT8 only | ✗ | ✗ | partial | N/A | Active | ✗ | Low |
| **PyTorch + torch.quant** | ✗ INT8 only | ✗ | ✗ | ✓ | ✓ | Active | ✗ | Medium |

---

## 4. FPGA Deployment Tool Comparison

### 4.1 FINN (AMD/Xilinx)

**What it is:** A compiler that takes a QONNX graph (from Brevitas), applies a series of
algebraic transformations (streamlining, folding, HLS layer conversion), generates HLS C++
IP blocks, and stitches them into a streaming dataflow pipeline deployed on FPGA PL.

**Architecture model:** Streaming dataflow. Data flows through a pipeline of HLS IP blocks
connected by FIFOs. For an MLP, each linear layer becomes an `mvau` (matrix-vector activation
unit) HLS IP. The pipeline runs at clock rate; a new input can enter the pipeline every N
cycles (N depends on folding configuration).

**INT4 support:** Native. FINN's HLS libraries (`finn-hlslib`) include `mvau` templates
parameterized on weight/activation bit-width. INT4 (and INT2, INT1) are first-class citizens;
FINN was originally designed for binarized/ternary networks.

**Multi-head (3 output tensors):**
Requires workaround (confirmed in gap-05-finn-multihead-fallback.md):

```python
class GolfDrexFINNExport(nn.Module):
    def forward(self, x):
        out = self.base(x)
        return torch.cat([out["action"], out["risk"], out["speed"]], dim=1)
# Output: single tensor [B, 15] — split on ARM PS
# HEAD_ACTION = slice(0, 5); HEAD_RISK = slice(5, 9); HEAD_SPEED = slice(9, 15)
```

FINN's `CreateDataflowPartition` expects a single output AXI-Stream port. Multi-output
graphs cause failures in `streamline.Streamline()` and `ConvertToHLS` transforms.

**Latency (75K param MLP on KV260 PL at 200 MHz):**
For an MLP [128→256→128→64→15], the pipeline depth is 4 stages. With typical folding
(PE=1, SIMD=1 as a conservative baseline), one inference takes O(max_layer_width) cycles.
At 200 MHz clock and PE=4, SIMD=4 (practical for KV260 resources):
- Estimated: 2–10 μs per inference (depends on folding parameters)
- Well under 50 μs budget for 20 Hz; enables 100–500 Hz operation
- Higher PE/SIMD → lower latency, higher LUT/DSP consumption

**KV260 resource fit:**
KV260 PL (xck26): ~117K LUTs, ~240 DSPs, ~144 BRAMs.
A 75K param INT4 MLP with moderate folding uses roughly:
- LUTs: ~15–40K (20–35% utilization)
- DSPs: ~20–60 (8–25% utilization)
- BRAMs: ~10–30 (7–21% utilization)
Fits comfortably. Leaves room for DMA engine, AXI interconnect, and sensor preprocessing IP.

**Complexity / Failure modes:**
- FINN pipeline has ~15–20 transformation passes. Each can fail silently or with cryptic
  ONNX graph errors.
- Common failures: (1) unsupported ONNX op (e.g., `Softmax` — must be removed before export
  for FINN; output raw logits, do softmax on ARM); (2) multi-output graph (use concat fix);
  (3) FINN version mismatch with Brevitas QONNX format.
- The concat fix for multi-head adds ~20 lines but is well-understood.
- Synthesis via Vivado (included in FINN flow) takes 20–60 minutes on a development machine.

**Maintenance / examples:** AMD-maintained. FINN GitHub (`Xilinx/finn`) has regular releases.
`finn-examples` repo contains ResNet, BNN-PYNQ, MobileNet targeting various Xilinx boards.
KV260 (Kria) target support added in FINN ≥ 0.9.

---

### 4.2 hls4ml (CERN/Google/FNAL)

**What it is:** A Python tool that converts a trained Keras (or ONNX) model directly into
Vivado HLS C++ code. No streaming dataflow — the model is a function call that processes
one batch at a time via `ap_fixed<W,I>` fixed-point arithmetic.

**Architecture model:** Function-call (combinational + pipelining). The HLS pragma
`#pragma HLS PIPELINE` unrolls inner loops so the function reinitiates every II cycles
(initiation interval). For small MLPs, II=1 is achievable (fully unrolled).

**INT4 support:** Via QKeras's `quantized_bits(4, ...)`. hls4ml maps these to `ap_fixed<4,0>`
in the C++ output. Internally, hls4ml supports any bit-width QKeras specifies; INT4 is not
special-cased but works because `ap_fixed` accepts arbitrary widths.

**INT4 maturity vs FINN:** Slightly lower. FINN's `mvau` was designed for 1–4 bit arithmetic
from day one. hls4ml's INT4 path goes through QKeras → `ap_fixed<4,0>` → Vivado HLS; this
works but the fixed-point arithmetic is less tightly optimized than FINN's custom HLS libs.
In practice, for a 75K param MLP, the difference is minimal.

**Multi-head:** Native. `model = keras.Model(inputs=inp, outputs=[action, risk, speed])` →
`hls4ml.converters.convert_from_keras_model(model, ...)` works directly. The HLS output
has separate result arrays. No workaround needed.

**Latency (75K param MLP on KV260 PL at 200 MHz):**
- With `hls_config["Precision"] = "ap_fixed<4,0>"` (INT4) and `ReuseFactor=1` (fully unrolled):
  Estimated 1–10 μs per inference (similar to FINN for this model size)
- With `ReuseFactor > 1` (resource sharing, reduce LUT cost): latency scales proportionally
- Latency: `max_layer_width × ReuseFactor × clock_period`
- At 200 MHz, ReuseFactor=1: ~1–5 μs (clock gating dominates for tiny layers)

**KV260 resource fit:**
- Fully unrolled (ReuseFactor=1): higher LUT/DSP, lower latency. Likely 30–60% LUT utilization.
- Folded (ReuseFactor=4+): lower LUT, higher latency. More room for other IP.
- Same comfortable fit as FINN.

**Complexity / Failure modes:**
- Lower complexity than FINN — no compiler pipeline to debug, no ONNX graph transforms.
- `convert_from_keras_model` can fail on: (1) unsupported layer types (non-Keras custom
  layers, some RNN variants); (2) incompatible QKeras version vs hls4ml version; (3) Vivado
  HLS simulation/synthesis failures on extreme precision choices.
- hls4ml's main failure mode is **incorrect `ap_fixed` overflow behavior** — if the integer
  bits are set too low, intermediate products overflow silently and the hardware output
  diverges from the software simulation. Use `ap_fixed<4,0,AP_SAT>` (saturation mode) in
  config to catch this.
- No concat/multi-output complexity.

**Maintenance / examples:** Active. FastML / hls4ml releases track Keras and Vivado HLS
versions. CERN uses it for LHC trigger systems (latency budget of 1 μs!). Many examples
including Zynq boards. The `hls4ml-tutorial` has KV260/ZCU family notebooks.

---

### 4.3 TFLite for Microcontrollers (TFLM)

**Target:** ARM Cortex-M microcontrollers (STM32, nRF52, etc.). Not FPGA.

**KV260 applicability:** None. TFLM runs on the Cortex-M profile (no MMU, no OS). The KV260
ARM PS is a Cortex-A53 (application processor) — TFLM can technically run there but provides
no PL (FPGA) acceleration.

**Verdict: Skip entirely.** Even as a PS fallback, use ONNX Runtime CPU EP instead.

---

### 4.4 Vitis AI (AMD)

**What it is:** AMD's production ML deployment platform. Provides a DPU (Deep Learning
Processing Unit) IP block that is instantiated in the FPGA PL, and a compiler (`vai_c`) that
maps models to DPU instructions.

**DPU overhead for a 75K param model:**
The DPU IP itself consumes a fixed cost regardless of model size:
- DPU B512 / B1024 on KV260: 20–40K LUTs, 60–120 DSPs, 32–64 BRAMs as the IP core alone
- This is before the model occupies any additional resources
- For a 75K param MLP, this overhead represents 50–100%+ of the model's own resource needs

**INT4 support:**
- Vitis AI DPU (B-series) supports INT8 natively. INT4 is listed as "supported" in
  Vitis AI ≥ 2.0 but requires the W4A8 (4-bit weights, 8-bit activations) profile, not
  symmetric INT4 weights AND INT4 activations (W4A4).
- Brevitas INT4 activations (A4) → Vitis AI is not a supported export path. The
  `vai_q_pytorch` quantizer uses a different quantization scheme (channel-wise scales,
  floor rounding) incompatible with Brevitas QONNX.
- To use Vitis AI, you would re-quantize to INT8 weights via `vai_q_pytorch` and lose the
  INT4 activation advantage.

**Multi-head (3 outputs):** Technically supported in newer DPU firmware, but the DPU was
designed for image classification/detection. The compiler (`vai_c`) may require reshape
layers and subgraph splitting for non-standard topologies.

**Deployment complexity:**
- Requires Vitis AI platform (Petalinux + DPU overlay bitstream) pre-built for KV260 — AMD
  distributes this as a Kria KV260 Vitis AI package.
- Runtime API uses Xilinx's VART (Vitis AI RunTime) Python/C++ bindings.
- More infrastructure than FINN or hls4ml for a simple MLP.

**When Vitis AI makes sense:**
- Large CNNs (ResNet-50, MobileNet-V2+) where the DPU's parallelism pays off
- When the model is already quantized to INT8 by design
- Production deployments that need the Vitis AI ecosystem (model zoo, pre-built platforms)

**For GolfDrex:** The DPU overhead is too large relative to the model, INT4 activations are
not supported, and the deployment path is significantly more complex than FINN/hls4ml.

**Verdict: Not viable for GolfDrex.** The DPU fixed cost (~40K LUTs) for a 75K param model
running in microseconds is wasteful. Use FINN or hls4ml directly.

---

### 4.5 ONNXRuntime + XNNPACK

**What it is:** ARM-optimized inference runtime for Cortex-A processors. XNNPACK provides
NEON-accelerated linear algebra.

**FPGA applicability:** None. Runs on the KV260 ARM PS (Cortex-A53), not the PL.

**INT4 support:** Partial. ONNX Runtime's XNNPACK EP supports INT4 weights (via
`MatMulNBits` operator in ONNX opset 20+) for LLM use cases. For a standard INT4 MLP,
support is limited — `QuantizeLinear` with INT4 is in the ONNX spec but XNNPACK EP support
varies by version.

**Use case for GolfDrex:** Only relevant as an ARM fallback (Raspberry Pi, Jetson, KV260 PS
when FPGA is unavailable). For the FPGA fabric path, this tool is irrelevant.

**Verdict: PS-only fallback.** Useful if the FPGA path fails during development; run on ARM
PS at ~1–5 ms per inference as a debugging step. Not the production target.

---

## 5. FPGA Deployment Tools — Summary Table

| Tool | INT4 native | Multi-head | Latency (75K MLP) | KV260 fit | Complexity | Maintenance | Use case |
|------|-------------|------------|-------------------|-----------|------------|-------------|----------|
| **FINN** | ✓ native (W4A4) | workaround (concat) | 2–10 μs | ✓ comfortable | High | AMD active | Streaming dataflow, highest throughput |
| **hls4ml** | ✓ via ap_fixed | ✓ native | 1–10 μs | ✓ comfortable | Medium | CERN/HEP active | Function-call, fastest to working |
| **Vitis AI** | INT8 only (W4A8) | partial | ~50–200 μs (DPU overhead) | marginal | Very high | AMD active | Large CNNs only, overkill here |
| **TFLM** | ✗ | N/A | N/A (MCU only) | ✗ | Low | Active | Cortex-M MCUs only |
| **ONNX + XNNPACK** | partial | ✓ | ~1–5 ms (ARM PS) | ARM only | Low | Active | PS fallback only |

---

## 6. Key Questions Answered

### Q1: Is PyTorch+Brevitas+FINN genuinely the best path, or is QKeras+hls4ml actually easier for multi-head?

**Answer: For multi-head specifically, QKeras+hls4ml is easier.** FINN requires the concat
workaround (additional ~20 lines of code and a fixed slice-offset config). hls4ml handles
3-output Keras models natively with no changes.

However, for **production throughput** (highest inference rate on KV260 PL), FINN's streaming
dataflow pipeline has lower per-inference latency than hls4ml's function-call model, because
FINN pipelines inputs — a new inference starts every N cycles without waiting for the previous
one to complete (throughput ≠ latency).

**Decision matrix:**
- Prioritize correctness + fast iteration → QKeras + hls4ml
- Prioritize maximum inference rate + AMD-native toolchain → PyTorch + Brevitas + FINN
- In this project: start with FINN (current choice), use hls4ml as fallback if FINN export
  keeps failing after the concat fix

### Q2: Does JAX offer anything that matters for this model size?

**Answer: No.** At 75K params on tabular/state-vector inputs:
- Training speed: PyTorch and JAX are equivalent (GPU-bound; XLA JIT offers <10% speedup at
  this scale, often negative due to compilation overhead on first call)
- Research flexibility: JAX's `vmap`/`pmap` are useful for RL training with parallel envs,
  but the GolfDrex training pipeline uses a standard supervised/imitation learning loop
- FPGA exit: None from JAX. The only path would be JAX → ONNX (via `jax2onnx`, unstable
  for quantized models) → FINN/hls4ml, which adds an untested conversion layer with no
  community support

JAX is worth revisiting only if the project shifts to JAX-native RL (Brax/Gymnax) where
JAX's parallelism advantage is real.

### Q3: What is the actual complexity difference between FINN and hls4ml deployment?

**Answer: FINN is significantly more complex.** The complexity gap has several dimensions:

| Dimension | FINN | hls4ml |
|-----------|------|--------|
| Compilation steps | ~15–20 ONNX transforms + HLS gen + stitching + Vivado | 1 Python call → HLS gen → Vivado |
| Debug surface | ONNX graph at each transform step, plus HLS errors | HLS errors only |
| Failure frequency | Higher (many transforms that can silently mangle the graph) | Lower |
| Versioning | Brevitas QONNX format must match FINN version | QKeras version must match hls4ml version |
| Multi-head | Requires concat wrapper (confirmed workaround) | Zero extra code |
| Documentation | Sparse for edge cases; AMD GitHub issues are the real docs | Better documented; FastML tutorials exist |
| Synthesis time | 20–60 min (Vivado, included in FINN flow) | 20–60 min (Vivado, same) |

The end result of both is a Vivado synthesized bitstream. hls4ml gets there with less
intermediate failure surface.

### Q4: Is Vitis AI viable for a 75K param model (DPU overhead)?

**Answer: No.** Three compounding reasons:

1. **Resource overhead:** DPU B512 consumes ~20–40K LUTs as a fixed IP cost. For a 75K
   param MLP that FINN/hls4ml deploys in ~15–40K LUTs total, the DPU adds 50–100%
   overhead before the model runs a single multiply.

2. **INT4 mismatch:** Vitis AI's W4A8 profile does not match GolfDrex's W4A4 target
   (symmetric INT4 weights and activations). Switching to INT8 activations for Vitis AI
   would require re-quantizing the model from scratch with a different toolchain.

3. **Deployment complexity:** Vitis AI requires a pre-built Petalinux + DPU overlay, the
   VART runtime, and `vai_c` compilation. For a production golf cart controller, this is
   more infrastructure than FINN or hls4ml with no payoff at this model size.

---

## 7. Failure Modes Comparison

> Which framework fails less badly — and what does "failure" look like?

### PyTorch + Brevitas

| Failure mode | Probability | Recovery |
|---|---|---|
| INT4 class not found (import error) | High (confirmed gap-01) | Use custom mixin classes; well-documented fix |
| FINN rejects multi-output ONNX graph | High (confirmed gap-05) | Concat wrapper; known workaround |
| FINN transform fails on unsupported op (e.g. Softmax) | Medium | Remove from model before export; output logits only |
| Brevitas/FINN version mismatch (QONNX format change) | Medium | Pin versions; use `requirements.txt` lockfile |
| INT4 accuracy collapse (gradients vanish) | Low–Medium | Anneal from INT8; use `NarrowIntQuant` |
| Vivado synthesis fails (timing closure) | Low | Reduce folding (more cycles, less logic) |

**Characteristic failure style:** Cryptic errors deep in the FINN transform pipeline.
Hard to debug because the failure is N transforms away from your code.

### TF/Keras + QKeras → hls4ml

| Failure mode | Probability | Recovery |
|---|---|---|
| QKeras/hls4ml version mismatch | Medium | Pin `qkeras==X`, `hls4ml==Y` together |
| `ap_fixed` overflow (silent wrong output) | Medium | Use `AP_SAT`; run HLS simulation vs Keras |
| Unsupported layer in hls4ml (custom activations) | Low | Replace with standard activations |
| INT4 `ap_fixed<4,0>` HLS precision loss | Low | Verify HLS sim matches Keras INT4 output |
| Vivado HLS fails to meet timing (ReuseFactor too low) | Low | Increase ReuseFactor (more cycles) |
| Multi-head shape mismatch in HLS | Very low | Built-in; almost always works |

**Characteristic failure style:** Numerical divergence between HLS simulation and Keras
prediction (overflow). Detectable early with hls4ml's `hls_model.predict()` vs Keras diff.

### JAX + Flax → (no FPGA path)

**Failure mode: No FPGA exit at all.** This is not a recoverable failure — it's a
complete dead end. The framework would need to be abandoned entirely and the model retrained
in Brevitas or QKeras.

### Vitis AI

**Characteristic failure style:** DPU compilation errors ("unsupported subgraph"), silent
accuracy loss from INT8 quantization (vs INT4 target), and difficulty matching the DPU
platform version to the KV260 SDK version. Fails badly and is hard to debug; the tool is
designed for larger CNNs and the error messages assume that context.

---

## 8. RECOMMENDATION

### Primary path: PyTorch + Brevitas → FINN

**Rationale:**
1. **AMD-native integration.** Brevitas is AMD's own quantization library; FINN is AMD's own
   FPGA compiler. They are designed to work together and AMD has the most incentive to
   maintain this path for Kria/Zynq boards.
2. **True W4A4.** FINN supports symmetric INT4 weights and INT4 activations in hardware
   natively. hls4ml via `ap_fixed<4,0>` also works, but FINN's `mvau` HLS templates are
   more rigorously tested at sub-8-bit widths.
3. **Streaming throughput.** The golf cart's control loop benefits from FINN's pipeline
   architecture: a new sensor frame can enter the accelerator every few cycles while
   previous results are still flowing through, enabling burst inference at 100+ Hz.
4. **Known multi-head fix.** The concat workaround is documented, understood, and costs
   nothing at runtime (ARM demux is 3 slice operations).

**Apply these fixes before attempting FINN export:**
1. Replace `Int4WeightPerTensorFixedPoint` / `Int4ActPerTensorFixedPoint` with the custom
   mixin classes (gap-01-brevitas-api.md PATCH 1).
2. Wrap the model in `GolfDrexFINNExport` concat wrapper before `export_qonnx`
   (gap-05-finn-multihead-fallback.md, Option A).
3. Remove any `Softmax` or `Sigmoid` from the model before FINN export; apply on ARM PS.
4. Pin `brevitas>=0.9.0,<0.14.0` and `finn>=0.9` together in `requirements.txt`.

### Fallback path: QKeras + hls4ml (switch if FINN export keeps failing)

**Trigger to switch:** If the FINN compiler throws transform errors after the concat fix
and the concat fix is verified correct, switch to QKeras + hls4ml. The multi-head advantage
alone is worth it at that point.

**Migration cost:** Medium. The model architecture is the same; only the layer types change
(`QuantLinear` → `QDense`, `QuantReLU` → `QActivation`). Training loop is identical.
Export is simpler. Loss: some throughput on the streaming pipeline vs function-call model
(for a 75K MLP the difference is under 5 μs; not material for 20 Hz control).

### Skip entirely: JAX, TFLite, PyTorch torch.quantization, Vitis AI, TFLM, XNNPACK (for PL)

None of these deliver W4A4 to KV260 PL. XNNPACK is a valid PS fallback for integration
testing.

---

## 9. Version Pinning (Recommended)

```
# requirements.txt (training)
torch>=2.1.0,<2.9.0          # <2.9 to stay on TorchScript exporter (simpler)
brevitas>=0.9.0,<0.14.0      # export_qonnx stable in this range
onnx>=1.14.0,<1.17.0         # QONNX compatibility range

# FINN (separate env, AMD Docker recommended)
finn>=0.9.0

# OR: QKeras + hls4ml alternative
tensorflow>=2.12.0,<2.16.0
qkeras>=0.9.0
hls4ml>=0.7.0
```

---

## 10. Sources

| Resource | Notes |
|----------|-------|
| `gap-01-brevitas-api.md` (this project) | Brevitas API verification, confirmed INT4 class fixes |
| `gap-05-finn-multihead-fallback.md` (this project) | FINN multi-head workaround, hls4ml multi-head native support |
| `02-golfdex-model-qat.md` (this project) | Model architecture, parameter count, QAT training details |
| https://github.com/Xilinx/brevitas | Brevitas source, releases, API |
| https://github.com/Xilinx/finn | FINN source, issues, tutorials |
| https://finn.readthedocs.io/en/latest/internals.html | FINN dataflow graph requirements |
| https://fastmachinelearning.org/hls4ml/ | hls4ml documentation |
| https://fastmachinelearning.org/hls4ml/advanced/multi_output.html | hls4ml multi-output model support |
| https://github.com/google/qkeras | QKeras source |
| https://www.amd.com/en/products/software/adaptive-socs-and-fpgas/vitis-ai.html | Vitis AI DPU specs |

---

*Note: DuckDuckGo search API returned no results for all technical queries (the script is
the disambiguation API, not full-text web search). All findings are from training data
(cutoff mid-2025) and this project's existing gap research files. Verify FINN, Brevitas,
and hls4ml version-specific behavior against current source before implementing.*

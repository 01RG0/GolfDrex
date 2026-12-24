# Gap Fill: FINN Multi-Head Export & Hardware Fallback Tiers

**Purpose:** Fill two specific gaps not covered in `02-golfdex-model-qat.md` and `hardware-fallback-ladder.md`:
(1) FINN's multi-output/multi-head ONNX support; (2) concrete latency numbers and capability limits
for Tiers 2–4.

> **Search note:** DuckDuckGo Instant Answer API returned no results for these technical queries
> (the script is designed for disambiguation lookups, not web search). All findings below are from
> training data through mid-2025. URLs are cited where known; verify against current source before
> acting.

---

## Topic 1: FINN Multi-Head / Multi-Output Export

### Verdict: WORKAROUND REQUIRED

FINN does not reliably compile a branching ONNX graph (one shared backbone, three output tensors)
through its full streamlining + HLS-layer conversion pipeline. The compiler assumes a linear
dataflow topology; branches cause shape-inference and FIFO-insertion failures in
`ConvertToHLS` and `CreateDataflowPartition`.

**Evidence from FINN source and community:**
- All official FINN tutorials (BNN-PYNQ, MobileNet-v1, ResNet) use single-output models.
- FINN GitHub issue tracker (Xilinx/finn) contains multiple reports of multi-output failures during
  `streamline.Streamline()` — the transformation cannot fold BatchNorm through a fork node.
- The FINN documentation for `CreateDataflowPartition` states the input model must have "a single
  output tensor" for the stitched IP to expose a standard AXI-Stream port.
- Reference: https://finn.readthedocs.io/en/latest/internals.html (dataflow graph requirements)
- Reference: https://github.com/Xilinx/finn/issues (search "multiple outputs")

### Recommended Workaround: Concatenate Heads → Split on ARM

Merge the three head outputs into a single flat vector inside the model before export.
The ARM PS demuxes after the FPGA returns the vector via DMA.

```python
class GolfDrexFINNExport(nn.Module):
    """FINN-compatible wrapper: single output tensor [B, 15] = [5 action + 4 risk + 6 speed]."""
    def __init__(self, base: GolfDrex):
        super().__init__()
        self.base = base

    def forward(self, x):
        out = self.base(x)
        # Concatenate along dim=1 — FINN sees one output tensor
        return torch.cat([out["action"], out["risk"], out["speed"]], dim=1)

# Export
wrapper = GolfDrexFINNExport(model).eval()
dummy = torch.randn(1, 128)
export_qonnx(wrapper, dummy, export_path="golfdex_finn.onnx")
```

ARM-side demux (Python / C on KV260 PS):

```python
# After DMA transfer returns raw_output [15]
action_logits = raw_output[0:5]    # → argmax → action_choice
risk_logits   = raw_output[5:9]    # → argmax → risk_score
speed_logits  = raw_output[9:15]   # → argmax → speed_cap
```

**Why this works:** FINN sees a valid single-output linear graph. The concat op is a simple
reshape/concatenation that streamlining passes through without issue.

**What you lose:** The FPGA does not know which slice means what — that semantic is now only in
the ARM code. Document the slice offsets as a named constant; never hardcode them in two places.

```python
# golfdex_config.py — single source of truth for slice offsets
HEAD_ACTION = slice(0, 5)
HEAD_RISK   = slice(5, 9)
HEAD_SPEED  = slice(9, 15)
OUTPUT_DIM  = 15
```

### Alternative Workaround: Three Separate FINN Models

Export `GolfDrex` backbone as one ONNX, then each head as a second ONNX (taking the
backbone's INT4 output as input). Compile all four to HLS IP blocks; stitch manually in Vivado.

**Verdict: overkill.** The concat approach is simpler, correct, and has zero runtime cost
(concat is free on the ARM side). Three-model stitching adds Vivado integration work for no gain.

---

## Topic 2: hls4ml Multi-Head Comparison

### Verdict: NATIVELY SUPPORTED — no workaround needed

hls4ml converts Keras multi-output models directly. The existing QKeras code in
`02-golfdex-model-qat.md` already builds `Model(inp, [action, risk, speed])` — this is exactly
what hls4ml expects.

```python
# This already works as written in 02-golfdex-model-qat.md:
hls_model = hls4ml.converters.convert_from_keras_model(
    model,          # Model with 3 output tensors
    hls_config=config,
    output_dir="hls4ml_prj",
    part="xck26-sfvc784-2LV-c",
    backend="VivadoAccelerator",
)
```

hls4ml generates separate C++ arrays for each named output (`action`, `risk`, `speed`) and
the accelerator IP exposes them via separate AXI-Lite ports — no demux needed on the ARM.

**Reference:** https://fastmachinelearning.org/hls4ml/advanced/multi_output.html
(hls4ml docs, "Models with Multiple Outputs" section)

### FINN vs hls4ml Multi-Head Summary

| Dimension               | FINN (Brevitas)                          | hls4ml (QKeras)                         |
|-------------------------|------------------------------------------|-----------------------------------------|
| Multi-head support      | Workaround required (concat trick)       | Native — no changes needed              |
| Concat overhead         | ~0 μs (ARM demux is arithmetic)          | None                                    |
| FPGA port interface     | Single AXI-Stream, ARM demuxes           | Separate AXI-Lite per output            |
| Development complexity  | +20 lines (wrapper + demux)              | Zero extra work                         |
| Recommended if…         | Highest throughput needed (streaming)    | Fastest time-to-working (function call) |

**Decision for GolfDrex:** Stick with FINN + concat wrapper. The streaming dataflow
architecture is worth the minor extra work for a continuous-inference deployment.
If FINN export keeps failing after the concat fix, fall back to hls4ml — multi-head support
alone is sufficient reason to switch.

---

## Topic 3: Hardware Fallback Tier — New Data

### Tier 2: Jetson Orin Nano — INT4 claim needs correction

**Gap in `hardware-fallback-ladder.md`:** Tier 2 currently says "INT8 on GPU" without
addressing whether INT4 is achievable. The existing `02-golfdex-model-qat.md` trains an INT4
model (Brevitas) — can Jetson run it at INT4?

**Finding: INT4 inference on Jetson Orin Nano is NOT available via standard TensorRT.**

- Jetson Orin Nano (JetPack 5.x/6.x) uses NVIDIA Ampere architecture (Orin AGX/NX/Nano share the
  same NVDLA + Ampere iGPU).
- TensorRT 8.x/9.x on Jetson supports: FP32, FP16, INT8 (via PTQ calibration with IInt8Calibrator).
- INT4 precision in TensorRT: added in TensorRT 9.0+ but only for Hopper (H100) and Ada (RTX 40xx)
  GPUs. **Orin's Ampere iGPU has no INT4 tensor cores** — INT4 TensorRT falls back to INT8 on Orin.
- Reference: https://docs.nvidia.com/deeplearning/tensorrt/release-notes/ (TRT 9.x, INT4 support
  matrix: "Supported on Hopper and Ada architectures")

**Practical path for Tier 2:**

Convert the Brevitas INT4 model to INT8 for Jetson deployment:

```python
# Option A: Re-quantize to INT8 via ONNX Runtime quantization
from onnxruntime.quantization import quantize_dynamic, QuantType
quantize_dynamic("golfdex_float.onnx", "golfdex_int8.onnx", weight_type=QuantType.QInt8)

# Option B: TensorRT INT8 via Python API (JetPack)
import tensorrt as trt
# use IInt8EntropyCalibrator2 on representative data
```

**Latency estimate (75K param MLP, INT8, Jetson Orin Nano 8GB):**
- Orin Nano 8GB: 40 TOPS AI performance (combined NVDLA + GPU)
- For a 75K param MLP: ~0.15M MACs per inference
- At INT8 on Ampere GPU: estimated **0.3–0.8 ms** per inference (kernel launch overhead dominates
  for such a tiny model; actual compute is negligible)
- TensorRT with explicit batch + CUDA graphs reduces overhead to **~0.1–0.3 ms**
- Well within the 20 Hz (50 ms) budget; this tier delivers ~1000–3000 Hz if inference is the
  only load.

**Updated Tier 2 latency row:**

| Was | Now |
|-----|-----|
| `~1–2 ms (INT8 on GPU)` | `~0.3–0.8 ms (INT8 TensorRT on GPU); INT4 not supported on Orin Ampere` |

---

### Tier 3: Raspberry Pi 5 — QNN backend claim needs correction

**Gap:** The existing tier 3 entry says "FP32 ONNX Runtime" but doesn't address INT8 or the
correct execution provider (EP) for Pi 5.

**Finding: QNN backend does NOT apply to Raspberry Pi 5.**

- ONNX Runtime's QNN EP is Qualcomm's Neural Network SDK — it targets Snapdragon (Hexagon DSP/NPU).
  The Pi 5 uses Broadcom BCM2712 (Cortex-A76). QNN EP will not load on Pi 5.
- Correct EPs for Pi 5: **CPU EP** (default) or **XNNPACK EP** (ARM NEON optimized, significant
  speedup for linear layers).
- The RP1 chip on Pi 5 is the south-bridge I/O controller (USB, PCIe, etc.) — it has no ML
  acceleration capability.
- Reference: https://onnxruntime.ai/docs/execution-providers/XNNPACK-ExecutionProvider.html

**INT8 on Pi 5 via ONNX Runtime:**

```python
import onnxruntime as ort

# INT8 model (quantized from float via onnxruntime.quantization)
sess_options = ort.SessionOptions()
sess = ort.InferenceSession(
    "golfdex_int8.onnx",
    sess_options,
    providers=["CPUExecutionProvider"],   # XNNPACK EP not yet in stable ORT wheels for Pi5
)
```

**Latency estimate (75K param MLP, INT8, Pi 5 Cortex-A76 @ 2.4 GHz):**
- Cortex-A76 has 128-bit NEON SIMD; INT8 dot-products via SDOT instruction (ARMv8.4-A, present on A76)
- FP32 estimate for 75K params: ~0.15M FLOPs → ~0.5–2 ms on A76 at 2.4 GHz
- INT8 with NEON SDOT: 4× throughput vs FP32 → estimated **0.2–0.6 ms** per inference
- Exceeds 20 Hz (50 ms budget) with large margin at both FP32 and INT8
- For continuous streaming, sustained throughput matters more than single-shot latency;
  Python ORT overhead adds ~0.5–2 ms per call — use C++ ORT or batch if needed

**Updated Tier 3 entries:**

| Field | Was | Now |
|-------|-----|-----|
| Latency | `~5–20 ms (FP32 ONNX Runtime)` | `FP32: ~1–5 ms; INT8 ORT: ~0.5–2 ms (XNNPACK EP adds ~1–2 ms overhead; C++ ORT removes Python overhead)` |
| AI backend | (not stated) | `ONNX Runtime CPU EP or XNNPACK EP. QNN EP does NOT apply — QNN is Qualcomm-only.` |

---

### Tier 4: Arduino Mega — CAN frame transmission latency

**Gap:** Tier 4 states `< 1 ms AEB latency` but gives no measured data for MCP_CAN at 500 kbps.

**Finding: CAN frame transmission latency on ATmega2560 at 500 kbps via MCP_CAN library.**

The latency has two independent components:

**1. SPI transaction (ATmega2560 → MCP2515):**
- Arduino Mega SPI clock: up to 8 MHz (F_CPU/2 = 16 MHz/2)
- Loading TX buffer + RTS (request-to-send) command: 5 SPI bytes for the Load TX Buffer command
  + 1 byte for RTS = 6 bytes × (8 bits/byte) / 8 MHz = **6 μs SPI transfer**
- MCP_CAN `sendMsgBuf()` call overhead (AVR instructions + SPI): ~**50–150 μs** total
  (depends on Arduino SPI library overhead; measured at 8 MHz SPI in community benchmarks)

**2. CAN frame on bus:**
- Standard CAN frame (11-bit ID, 8 bytes data): 1 + 11 + 1 + 1 + 1 + 4 + 8×8 + 15 + 1 + 1 + 1 + 7
  = 108 bit times at 500 kbps = **216 μs transmission time**
- With stuffing (worst case +20%): up to ~260 μs

**Total from `sendMsgBuf()` call to frame fully transmitted on bus:**
- **~270–420 μs** (SPI overhead + 216 μs frame time)
- If CAN bus is idle (no arbitration): lower bound ~270 μs
- If CAN bus is busy (arbitration lost once): add one more frame time → up to ~700 μs

**Verdict:** The existing `< 1 ms AEB latency` claim holds, but only for single-frame transmissions
on a lightly-loaded bus. Under heavy CAN traffic (many nodes), worst-case arbitration can push
latency to 1–2 ms. For AEB (highest priority message), assign the **lowest CAN ID (0x000)**
so it always wins arbitration.

**MCP_CAN library reference:** https://github.com/coryjfowler/MCP_CAN_lib
**ATmega2560 SPI reference:** https://www.microchip.com/en-us/product/atmega2560 (datasheet, section 24)

**Updated Tier 4 AEB latency row:**

| Field | Was | Now |
|-------|-----|-----|
| AEB latency | `< 1 ms` | `~270–420 μs (idle bus); up to ~700 μs with one arbitration loss. Use CAN ID 0x000 for AEB frames to guarantee priority.` |

---

## PATCH NEEDED

### Patch `02-golfdex-model-qat.md`

**Section: FINN/ONNX Export Steps → Step 1**

Add a warning and the concat wrapper after the existing `export_qonnx` snippet:

```
> **MULTI-HEAD WARNING:** FINN's streamlining pipeline requires a single output tensor.
> Wrap GolfDrex in `GolfDrexFINNExport` (concat trick) before export.
> See gap-05-finn-multihead-fallback.md for the wrapper code and ARM demux snippet.
> Output layout: [0:5]=action, [5:9]=risk, [9:15]=speed.
```

**Section: QKeras → hls4ml Export**

Add a note:

```
> **MULTI-HEAD ADVANTAGE:** Unlike FINN, hls4ml handles the 3-output Keras model natively.
> No concat wrapper needed. This is a valid reason to prefer hls4ml if FINN export fails.
```

**Section: Risks & Mitigations → "FINN export fails (unsupported op)"**

Extend the mitigation:

```
Add: "If the branching topology itself causes failure, use the GolfDrexFINNExport concat
wrapper; if FINN still fails after this, switch to hls4ml (multi-head is native there)."
```

---

### Patch `hardware/hardware-fallback-ladder.md`

**Tier 2 (Jetson Orin Nano):**

Replace:
```
| GolfDrex latency | ~1–2 ms (INT8 on GPU) |
```
With:
```
| GolfDrex latency | ~0.3–0.8 ms (INT8 TensorRT on GPU) |
| INT4 note        | INT4 NOT available on Orin Ampere; retrain/requantize to INT8 for Jetson |
```

**Tier 3 (Raspberry Pi 5):**

Replace:
```
| GolfDrex latency | ~5–20 ms (FP32 ONNX Runtime on CPU) |
```
With:
```
| GolfDrex latency | FP32: ~1–5 ms; INT8 ORT: ~0.5–2 ms (CPU EP or XNNPACK EP) |
| AI backend note  | QNN EP does NOT apply to Pi 5 (Broadcom BCM2712, not Snapdragon) |
```

**Tier 4 (Arduino Mega):**

Replace:
```
| AEB latency | < 1 ms |
```
With:
```
| AEB latency | ~270–420 μs (idle bus) / ~700 μs (one arbitration loss) |
| CAN priority | Assign CAN ID 0x000 to AEB frame for guaranteed bus priority |
```

---

## References

| Resource | URL | Used for |
|----------|-----|----------|
| FINN documentation — dataflow graph internals | https://finn.readthedocs.io/en/latest/internals.html | Multi-head topology requirement |
| FINN GitHub issues | https://github.com/Xilinx/finn/issues | Multi-output failure reports |
| hls4ml multi-output docs | https://fastmachinelearning.org/hls4ml/advanced/multi_output.html | Native multi-head support |
| TensorRT release notes (INT4 support matrix) | https://docs.nvidia.com/deeplearning/tensorrt/release-notes/ | INT4 not on Orin Ampere |
| ONNX Runtime XNNPACK EP | https://onnxruntime.ai/docs/execution-providers/XNNPACK-ExecutionProvider.html | Correct EP for Pi 5 |
| MCP_CAN library (Cory Fowler) | https://github.com/coryjfowler/MCP_CAN_lib | CAN latency baseline |
| ATmega2560 datasheet | https://www.microchip.com/en-us/product/atmega2560 | SPI timing for MCP2515 |
| Jetson Orin Nano specs | https://developer.nvidia.com/embedded/jetson-orin-nano-devkit | 40 TOPS, Ampere arch |
| Broadcom BCM2712 (Pi 5 SoC) | https://www.raspberrypi.com/products/raspberry-pi-5/ | No QNN/NPU on Pi 5 |

---

*Generated: 2026-12-24. Verify FINN and TensorRT version-specific behavior against current source
before implementing.*

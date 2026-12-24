# Gap Fill — Brevitas API Verification (gap-01)

**Purpose:** Verify that the Brevitas API calls in `02-golfdex-model-qat.md` match the
actual current library (0.9+/0.10+). Sourced from live GitHub fetches of the Brevitas
master branch and tagged releases v0.8.0 and v0.9.0.

**Research date:** 2026-12-24  
**Brevitas source verified against:** `master` branch + tags `v0.8.0`, `v0.9.0`

---

## 1. `Int4WeightPerTensorFixedPoint` — Weight Quantizer

**Status: CHANGED (class never existed under this exact name)**

The class `Int4WeightPerTensorFixedPoint` does **not exist** in Brevitas at any version
(verified in v0.8.0, v0.9.0, and current master). It is not in `fixed_point.py` or
`scaled_int.py`.

The only INT4 weight class that exists is:

```
Int4WeightPerTensorFixedPointDecoupled
```

This is marked **experimental** and is designed specifically for depthwise separable
(decoupled L2/inf norm) weights. It is **not** the right base for a general MLP weight
quantizer.

### Correct approach for a general INT4 symmetric per-tensor weight quantizer

Inherit from the same mixin chain as `Int8WeightPerTensorFixedPoint` and override
`bit_width`:

```python
# fixed_point.py inheritance for Int8WeightPerTensorFixedPoint:
# NarrowIntQuant, MaxStatsScaling, PerTensorPoTScaling8bit, WeightQuantSolver

from brevitas.quant.base import NarrowIntQuant, MaxStatsScaling, PerTensorPoTScaling8bit
from brevitas.quant.solver import WeightQuantSolver

class Int4WeightPerTensorFixedPoint(
        NarrowIntQuant,
        MaxStatsScaling,
        PerTensorPoTScaling8bit,
        WeightQuantSolver):
    bit_width = 4   # overrides bit_width=8 from PerTensorPoTScaling8bit via MRO
```

`NarrowIntQuant` gives: `signed=True, narrow_range=True, zero_point=0` (symmetric).  
`MaxStatsScaling` gives: scale derived from weight abs-max statistics.  
`PerTensorPoTScaling8bit` gives: power-of-two per-tensor scale (the `8bit` suffix in the
class name refers to the default; overriding `bit_width=4` on the subclass takes effect
through Python MRO).

**Source:** `src/brevitas/quant/fixed_point.py` (master), `src/brevitas/quant/base.py` (master)  
URLs:
- https://raw.githubusercontent.com/Xilinx/brevitas/master/src/brevitas/quant/fixed_point.py
- https://raw.githubusercontent.com/Xilinx/brevitas/master/src/brevitas/quant/base.py

---

## 2. `Int4ActPerTensorFixedPoint` — Activation Quantizer

**Status: CHANGED (class never existed under this exact name)**

The class `Int4ActPerTensorFixedPoint` does **not exist** in Brevitas at any version.
No Int4 activation quantizer class exists in `fixed_point.py` or `scaled_int.py` in any
tagged release.

### Correct approach for a general INT4 symmetric per-tensor activation quantizer

Inherit from the same mixin chain as `Int8ActPerTensorFixedPoint` and override `bit_width`:

```python
# fixed_point.py inheritance for Int8ActPerTensorFixedPoint:
# IntQuant, ParamFromRuntimePercentileScaling, PerTensorPoTScaling8bit, ActQuantSolver

from brevitas.quant.base import IntQuant, ParamFromRuntimePercentileScaling, PerTensorPoTScaling8bit
from brevitas.quant.solver import ActQuantSolver

class Int4ActPerTensorFixedPoint(
        IntQuant,
        ParamFromRuntimePercentileScaling,
        PerTensorPoTScaling8bit,
        ActQuantSolver):
    bit_width = 4   # overrides bit_width=8 from PerTensorPoTScaling8bit via MRO
```

`IntQuant` gives: `signed=True, narrow_range=False, zero_point=0` (standard symmetric).  
`ParamFromRuntimePercentileScaling` gives: scale initialized from runtime stats, then
learned as a parameter — suitable for QAT.

**Source:** same files as Q1.

---

## 3. `export_qonnx` from `brevitas.export`

**Status: CONFIRMED**

`export_qonnx` is defined in `brevitas/export/__init__.py` on master and was present in
v0.9.0. The function signature accepts `*args, **kwargs` and routes to either
`QONNXManager.export()` (TorchScript path, default for PyTorch < 2.9) or
`QONNXDynamoManager.export()` (dynamo path, default for PyTorch >= 2.9).

The call in `02-golfdex-model-qat.md`:

```python
export_qonnx(model, dummy_input, export_path="golfdex.onnx")
```

is correct for PyTorch < 2.9. For PyTorch >= 2.9, the dynamo exporter activates
automatically; the call syntax is the same.

**Note from releases page (v0.11.0):** The older `export_brevitas_onnx` / "ONNX QOp"
export was removed in v0.11.0. `export_qonnx` is the replacement and is the correct
function to use.

**Source:**
- https://github.com/Xilinx/brevitas/blob/master/src/brevitas/export/__init__.py

---

## 4. FINN Multi-Output ONNX Export (3-head model)

**Status: UNVERIFIED — caution required**

FINN's internal streamlining transformations handle fork nodes (one tensor feeding multiple
consumers), confirmed by `MoveOpPastFork` and related transforms in
`finn/transformation/streamline/reorder.py`. This suggests FINN can process graphs where
an intermediate tensor branches.

However, an ONNX graph with **three separate top-level output tensors** (i.e., the ONNX
`model.graph.output` list has 3 entries) is a different question. FINN's standard examples
all show single-output dataflow graphs. No GitHub issue or documentation page confirmed
multi-output top-level support.

The model in `02-golfdex-model-qat.md` returns a dict:

```python
return {
    "action": self.head_action(x),
    "risk":   self.head_risk(x),
    "speed":  self.head_speed(x),
}
```

ONNX export of this forward will produce an ONNX graph with **3 output nodes**. Whether
FINN's compiler accepts this is unconfirmed.

### Known risk

FINN's `Streamline` and `ConvertToHLS` transformations may silently fail or produce
incorrect HLS on multi-output graphs because the dataflow partitioner expects a single
output stream.

### Recommended workarounds (safest first)

**Option A — Single tensor output (recommended for FINN path):**

Concatenate head logits before returning, split on the ARM/PS side:

```python
def forward(self, x):
    x = self.relu3(self.fc3(x)).value
    # Concatenate: [B, 5+4+6] = [B, 15]
    return torch.cat([
        self.head_action(x),   # [B, 5]
        self.head_risk(x),     # [B, 4]
        self.head_speed(x),    # [B, 6]
    ], dim=1)
# On the ARM: action=out[:5], risk=out[5:9], speed=out[9:]
```

This produces a single-output ONNX graph that FINN handles cleanly.

**Option B — Export three separate ONNX files:**

```python
# Shared trunk model
class GolfDrexTrunk(nn.Module): ...      # returns fc3 output [B, 64]

# Per-head wrappers
class HeadAction(nn.Module): ...         # trunk + head_action
class HeadRisk(nn.Module): ...           # trunk + head_risk
class HeadSpeed(nn.Module): ...          # trunk + head_speed

export_qonnx(HeadAction(...), dummy, export_path="golfdex_action.onnx")
export_qonnx(HeadRisk(...),   dummy, export_path="golfdex_risk.onnx")
export_qonnx(HeadSpeed(...),  dummy, export_path="golfdex_speed.onnx")
```

Downside: three FINN builds, three DMA channels, higher resource use on KV260.

**Option C — hls4ml fallback:**

hls4ml natively supports multi-output Keras models (the QKeras example in
`02-golfdex-model-qat.md` already returns `[action, risk, speed]`). If FINN rejects the
multi-output graph, the hls4ml path avoids this issue entirely.

**Recommendation:** Use Option A for the FINN path. Single-output export is the
lowest-risk change and costs nothing at inference (the ARM already needs to interpret
the output tensor regardless).

---

## 5. Minimum Brevitas Version for `export_qonnx`

**Status: CONFIRMED (>= 0.9.0)**

`export_qonnx` is present in the v0.9.0 tagged release source. The claim in
`02-golfdex-model-qat.md` ("Available in brevitas >= 0.9") is correct.

The copyright header in `export/__init__.py` reads "Copyright (C) 2023, Advanced Micro
Devices, Inc." — consistent with the 0.9.x timeframe.

---

## 6. Breaking Changes: Brevitas 0.8 → 0.10

**Status: PARTIALLY VERIFIED**

Changes confirmed from the GitHub releases page:

| Version | Change relevant to GolfDrex |
|---------|------------------------------|
| v0.11.0 | `export_brevitas_onnx` / ONNX QOp export removed — use `export_qonnx` instead (project already does this) |
| v0.13.0 | `export_qonnx` with `dynamo=True` added; PyTorch >= 2.9 uses dynamo by default |

**Layer-name stability:** `QuantLinear`, `QuantReLU`, `QuantIdentity` from `brevitas.nn`
appear in both old and current source without renaming. No breaking change found for the
usage pattern in `02-golfdex-model-qat.md`.

**`return_quant_tensor`:** This parameter is used extensively in the project file. It is
present in current Brevitas (`brevitas.nn`) and was not removed between 0.8 and 0.10.

**`x.value` unwrap:** The line `x = x.value` to unwrap a `QuantTensor` to a plain tensor
before the float heads is the correct idiom in both old and current Brevitas. No change
found.

**Unverified:** Full changelog between 0.8.0 and 0.10.x was not accessible (CHANGELOG.md
returned 404 at HEAD). The above is based on the GitHub releases page (which only showed
entries from v0.10.2 onward) and source inspection.

---

## PATCH NEEDED — Changes Required in `02-golfdex-model-qat.md`

The following changes are required. The file should NOT be patched in-place until the
team confirms the Brevitas version they intend to use.

### PATCH 1 — Replace import and class definitions (HIGH PRIORITY)

**Current code (incorrect — these classes do not exist in Brevitas):**

```python
from brevitas.quant import Int4WeightPerTensorFixedPoint
from brevitas.quant import Int4ActPerTensorFixedPoint

class W4(Int4WeightPerTensorFixedPoint):
    bit_width = 4
    scaling_impl_type = "stats"
    restrict_scaling_type = "log_fp"
    zero_point_impl_type = "zero"

class A4(Int4ActPerTensorFixedPoint):
    bit_width = 4
    scaling_impl_type = "parameter_from_stats"
```

**Replacement (uses actual Brevitas base classes):**

```python
from brevitas.quant.base import (
    NarrowIntQuant, IntQuant,
    MaxStatsScaling, ParamFromRuntimePercentileScaling,
    PerTensorPoTScaling8bit,
)
from brevitas.quant.solver import WeightQuantSolver, ActQuantSolver

class W4(NarrowIntQuant, MaxStatsScaling, PerTensorPoTScaling8bit, WeightQuantSolver):
    """Symmetric INT4 per-tensor fixed-point weight quantizer."""
    bit_width = 4

class A4(IntQuant, ParamFromRuntimePercentileScaling, PerTensorPoTScaling8bit, ActQuantSolver):
    """Symmetric INT4 per-tensor fixed-point activation quantizer (learned scale)."""
    bit_width = 4
```

The `scaling_impl_type` and `restrict_scaling_type` string attributes in the original are
not the Brevitas API — Brevitas uses injector-based class composition, not string config
fields. The mixin classes encode those choices.

### PATCH 2 — FINN export section: clarify multi-output risk (MEDIUM PRIORITY)

Add a warning before the `export_qonnx` call in Step 1:

```
> **Multi-head FINN risk:** The model's `forward()` returns a dict of 3 tensors.
> ONNX export will produce a 3-output graph. FINN may not support multi-output
> graphs in its streamlining pipeline. Use the single-tensor concatenation pattern
> (see gap-01-brevitas-api.md Option A) for the FINN path, or switch to the
> hls4ml/QKeras path which natively supports multi-output.
```

### PATCH 3 — Quantization Configuration table (LOW PRIORITY)

The table row:

```
| Weights: **INT4 symmetric per-tensor** (`Int4WeightPerTensorFixedPoint`) |
```

should be updated to:

```
| Weights: **INT4 symmetric per-tensor** (custom `W4` class — see gap-01) |
```

Same for the activations row referencing `Int4ActPerTensorFixedPoint`.

---

## Summary

| Item | Verdict |
|------|---------|
| `Int4WeightPerTensorFixedPoint` | CHANGED — class never existed; must be defined from base mixins |
| `Int4ActPerTensorFixedPoint` | CHANGED — class never existed; must be defined from base mixins |
| `export_qonnx` from `brevitas.export` | CONFIRMED |
| FINN multi-output ONNX (3 heads) | UNVERIFIED — high risk; use single-tensor concat export |
| Minimum version for `export_qonnx` | CONFIRMED >= 0.9.0 |
| `QuantLinear`/`QuantReLU`/`QuantIdentity` names | CONFIRMED stable |
| `return_quant_tensor` parameter | CONFIRMED present |
| `x.value` unwrap idiom | CONFIRMED correct |

---

## Sources

| Resource | URL |
|----------|-----|
| Brevitas fixed_point.py (master) | https://raw.githubusercontent.com/Xilinx/brevitas/master/src/brevitas/quant/fixed_point.py |
| Brevitas fixed_point.py (v0.9.0) | https://raw.githubusercontent.com/Xilinx/brevitas/refs/tags/v0.9.0/src/brevitas/quant/fixed_point.py |
| Brevitas fixed_point.py (v0.8.0) | https://raw.githubusercontent.com/Xilinx/brevitas/refs/tags/v0.8.0/src/brevitas/quant/fixed_point.py |
| Brevitas scaled_int.py (master) | https://raw.githubusercontent.com/Xilinx/brevitas/master/src/brevitas/quant/scaled_int.py |
| Brevitas base.py (master) | https://raw.githubusercontent.com/Xilinx/brevitas/master/src/brevitas/quant/base.py |
| Brevitas export/__init__.py (master) | https://github.com/Xilinx/brevitas/blob/master/src/brevitas/export/__init__.py |
| Brevitas GitHub releases | https://github.com/Xilinx/brevitas/releases |
| FINN streamline reorder.py | https://github.com/Xilinx/finn/blob/master/src/finn/transformation/streamline/reorder.py |

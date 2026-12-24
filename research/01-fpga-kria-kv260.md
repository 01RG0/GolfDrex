# AMD Kria KV260 — FPGA Neural Network Deployment Research
*Research compiled: 2026-12-24 | For: Autonomous Golf Cart Project*
*Sources: AMD/Xilinx official datasheets, FINN readthedocs, hls4ml docs, academic papers (Aug 2025 knowledge cutoff)*

---

## Platform Overview (KV260 Specs)

### What is the Kria KV260?

The **AMD Kria KV260 Vision AI Starter Kit** is a production-grade edge AI platform built around the **XCK26 SoM** (System on Module). The XCK26 is functionally equivalent to a **Zynq UltraScale+ MPSoC XCZU5EG**, combining a hard ARM CPU subsystem (PS) with a soft FPGA fabric (PL) on a single die.

It is not a development board in the traditional sense — the SOM itself is an industrial-grade component (rated for extended temperature), and the KV260 carrier board provides the peripherals for prototyping. This distinction matters: the same SOM can be dropped into a custom automotive carrier board later.

### FPGA Fabric Resources (XCK26 / XCZU5EG-class)

| Resource | Count | Notes |
|---|---|---|
| CLB LUTs | 117,120 | For logic and distributed RAM |
| CLB Flip-Flops | 234,240 | Pipelined registers |
| BRAM (RAMB36E2) | 144 blocks | 36 Kbits each = **648 KB total** |
| BRAM (RAMB18E2) | 288 blocks | Same silicon, accessed as half-blocks |
| BRAM total | **5,184 Kbits (648 KB)** | Entire FPGA on-chip SRAM budget |
| UltraRAM (URAM) | **0** | URAM starts at ZU7+ class devices |
| DSP58E2 slices | 1,248 | 27×18-bit multipliers + accumulator |
| System Logic Cells | ~256K | Marketing equivalent |

> **Key implication for NN:** No URAMs means all on-chip weight storage must fit in 648 KB BRAM. This is tight for large models but entirely sufficient for sub-1 MB 4-bit MLPs/1D-CNNs. See BRAM Budget section.

### Processing System (PS) — ARM Side

| Component | Spec |
|---|---|
| CPU | Quad-core ARM Cortex-A53 @ 1.5 GHz (64-bit) |
| Real-time CPU | Dual-core ARM Cortex-R5F @ 600 MHz |
| GPU | Mali-400 MP2 (OpenGL ES, minor AI use) |
| Memory (on SOM) | 4 GB LPDDR4 (PS-side, shared PS/PL via AXI) |
| Storage | 16 GB eMMC + microSD slot |
| OS support | Ubuntu 22.04, PetaLinux, PYNQ 3.x |

### Power Budget

| Mode | Typical Draw |
|---|---|
| Idle (Linux boot) | ~3–4 W |
| CPU-only inference | ~5–6 W |
| PL active (medium utilization) | **8–12 W** |
| Peak (full PL + PS load) | ~20–25 W |
| **Target for golf cart** | **5–15 W** ✓ |

The KV260 comfortably hits the 5–15 W target when running a compact NN accelerator in PL with the A53 managing control logic. Achieving <8 W is realistic for a small MLP/1D-CNN overlay with moderate PL utilization.

### Input/Output Relevant to Autonomous Vehicle

- **GigE Vision** (2× MIPI CSI-2) — camera inputs
- **USB 3.0** — lidar/sensor connection
- **CAN / UART / SPI / I2C** via GPIO header — actuator bus integration
- **PCIe Gen2 ×1** — expansion (radar module option)
- **12V DC input** — compatible with golf cart 12V auxiliary rail

---

## FINN vs hls4ml Comparison

Both frameworks convert trained quantized neural networks into synthesizable RTL (HLS or direct Verilog), targeting Xilinx FPGAs. They serve different use cases.

### FINN (Fast Inference on FPGAs)

**Origin:** AMD/Xilinx Research, now actively maintained open-source.
**GitHub:** `https://github.com/Xilinx/finn`
**Docs:** `https://finn.readthedocs.io/`

FINN targets **streaming dataflow** architectures: each layer is a hardware block, layers are connected by FIFO streams, and inference is fully pipelined. The latency is determined by the pipeline depth, not the sequential layer execution.

**Quantization backend:** Brevitas (`https://github.com/Xilinx/brevitas`) — PyTorch-based, supports INT1 through INT8 (and mixed precision per layer). The 4-bit case (INT4 activations + INT4 weights) is fully supported.

**Supported layer types:**
- Fully-connected / Linear (MLP) ✓
- Conv1D (via ConvolutionInputGenerator) ✓
- Conv2D ✓
- Depthwise Conv ✓
- MaxPool, AvgPool ✓
- BatchNorm (absorbed/folded into preceding layer weights at export) ✓
- Activation: thresholding-based (quantized ReLU, etc.) ✓

**BRAM-only inference:** Explicitly supported via `mem_mode="decoupled"` or `"const"`. With `"const"` mode, weight memories are compiled directly into the BRAM initialization (`.mem` files), and the accelerator never reads from DDR during inference. This eliminates DDR latency stalls completely — critical for hard real-time use.

**Folding parameters** control the parallelism/resource tradeoff:
- `PE` (Processing Elements per layer): higher = more DSPs/LUTs, lower latency
- `SIMD` (input channels processed in parallel): higher = more resources, more bandwidth

**Build flow:**
```
PyTorch model (Brevitas) → export ONNX → FINN transformations (Python)
→ per-layer HLS IP → Vivado stitched project → bitstream (.bit + .hwh)
→ deploy via PYNQ or bare-metal
```

**Realistic latency for small MLP on KV260:** 1–50 µs depending on folding configuration.

**Drawbacks:**
- Complex build environment (Docker recommended, 30–90 min Vivado runs)
- Steep learning curve on folding configuration
- Limited to Brevitas-trained models (not Keras QAT directly)

---

### hls4ml (High-Level Synthesis for Machine Learning)

**Origin:** CERN / Fermilab, designed for LHC trigger systems requiring nanosecond-scale inference.
**GitHub:** `https://github.com/fastmachinelearning/hls4ml`
**Docs:** `https://fastmachinelearning.org/hls4ml/`

hls4ml generates Vitis HLS (or Vivado HLS) C++ code from a Keras or PyTorch model, which is then synthesized to FPGA fabric. It targets **ultra-low latency** for small networks.

**Quantization backend:** QKeras (`quantized_bits(4, 0)` for INT4 weights and activations), or hls4ml's own `hls_model.config` precision settings.

**Supported layer types:**
- Dense (fully-connected / MLP) ✓
- Conv1D, Conv2D ✓
- LSTM, GRU ✓ (less common for inference acceleration)
- BatchNorm, Activation ✓

**Key configuration knobs:**
- `io_type: "io_parallel"` — all inputs processed simultaneously (lowest latency, highest resource)
- `io_type: "io_stream"` — pipelined streaming (similar to FINN's approach)
- `reuse_factor` — multiplies when each DSP/multiplier is reused across operations (tradeoff: higher = fewer resources, higher latency)

**BRAM-only inference:** Achievable by setting `Strategy: "Resource"` and keeping model small enough. Weights are stored as HLS arrays, synthesized to BRAM by Vivado.

**Build flow:**
```python
import hls4ml
hls_model = hls4ml.converters.convert_from_keras_model(
    model, hls_config=config,
    output_dir='hls4ml_project',
    part='xck26-sfvc784-2LV-c'  # KV260 part
)
hls_model.compile()   # Vivado HLS synthesis
hls_model.build()     # Vivado P&R, generates bitstream
```

**Realistic latency for small MLP:** 10–500 ns (io_parallel) to 1–10 µs (io_stream with reuse).

---

### Head-to-Head Comparison

| Aspect | FINN | hls4ml |
|---|---|---|
| **Best for** | Moderate networks, streaming inference, batch throughput | Tiny nets, minimum possible latency |
| **Quantization** | Brevitas INT1–INT8 | QKeras INT2–INT16 |
| **4-bit support** | Yes (native) | Yes (via QKeras) |
| **MLP support** | Yes (StreamingFCLayer) | Yes (Dense) |
| **1D-CNN support** | Yes (ConvolutionInputGenerator1D) | Yes (Conv1D) |
| **BRAM-only** | Yes (`mem_mode="const"`) | Yes (small models fit naturally) |
| **Typical latency** | 1–50 µs | 10 ns – 1 µs |
| **Workflow complexity** | High (Docker, Python transforms, 5+ steps) | Medium (single Python convert + build) |
| **Vivado/Vitis HLS** | Vitis HLS generated internally | Vitis HLS generated by hls4ml |
| **Community** | AMD-backed, active | CERN/Fermilab, very active |
| **PS integration** | PYNQ overlay or AXI DMA | PYNQ overlay or AXI DMA |
| **DDR-free inference** | Yes (designed for it) | Yes (for small models) |
| **Pretrained model formats** | PyTorch via Brevitas only | Keras, PyTorch, ONNX |

### Recommendation for Golf Cart Project

**Use hls4ml** if the model is a simple MLP (< 5 layers, < 100K parameters) and you want the simplest path to a working bitstream.

**Use FINN** if you need:
- 1D-CNN with well-defined streaming input (sensor time series)
- Higher throughput (multiple inferences per second from buffered sensor data)
- Tighter control over BRAM allocation and pipeline parallelism

For a **compact 4-bit MLP/1D-CNN doing real-time autonomous decisions** on the KV260, **FINN is the stronger long-term choice** because its dataflow architecture naturally maps to the continuous sensor-to-decision pipeline. hls4ml is a faster first prototype.

---

## 4-bit MLP Deployment Steps

### Path A: FINN (Recommended for Production)

#### Step 1 — Train with Brevitas
```python
import brevitas.nn as qnn
import torch.nn as nn

class CartDecisionNet(nn.Module):
    def __init__(self):
        super().__init__()
        self.fc1 = qnn.QuantLinear(32, 64,
            weight_bit_width=4, bias=False,
            weight_quant=Int4WeightPerTensorFixedPoint)
        self.act1 = qnn.QuantReLU(bit_width=4)
        self.fc2 = qnn.QuantLinear(64, 32,
            weight_bit_width=4, bias=False)
        self.act2 = qnn.QuantReLU(bit_width=4)
        self.fc3 = qnn.QuantLinear(32, 4,
            weight_bit_width=4, bias=False)
        # 4 outputs: steer_left, steer_right, accel, brake
```

Important: use `bias=False` throughout — FINN absorbs biases into thresholding parameters, but explicit biases complicate export.

#### Step 2 — Export to FINN-ONNX
```python
from finn.util.pytorch import ToIEEEFloat
from brevitas.export import export_qonnx

export_qonnx(model, input_shape=(1, 32),
             export_path="cart_net.onnx")
```

#### Step 3 — FINN Transformation Pipeline
```python
from finn.transformation.fpgadataflow.make_pynq_driver import MakePYNQDriver
from finn.builder.build_dataflow import build_dataflow_cfg
from finn.builder.build_dataflow_config import (
    DataflowBuildConfig, TargetPlatform
)

cfg = DataflowBuildConfig(
    output_dir="output_kv260",
    target_fps=1000,            # 1000 decisions/sec target
    synth_clk_period_ns=10.0,   # 100 MHz
    board="KV260",
    shell_flow_type=ShellFlowType.VIVADO_ZYNQ,
    generate_outputs=[
        DataflowOutputType.ESTIMATE_REPORTS,
        DataflowOutputType.BITFILE,
        DataflowOutputType.PYNQ_DRIVER,
    ],
)
build_dataflow_cfg("cart_net.onnx", cfg)
```

#### Step 4 — Set Folding for BRAM-Only
In the generated `folding_config.json`, set `mem_mode: "const"` for all FC layers. This compiles weights into BRAM ROM rather than fetching from DDR:
```json
{
  "StreamingFCLayer_Batch_0": {
    "PE": 8, "SIMD": 4,
    "mem_mode": "const",
    "ram_style": "block"
  }
}
```

#### Step 5 — Synthesize and Deploy
```bash
# Inside FINN Docker container
cd /workspace
python -m finn.builder.build_dataflow cart_net.onnx --config cfg.json
# Expect 45–90 min for Vivado P&R on KV260
```

Deploy via PYNQ:
```python
from pynq import Overlay
ol = Overlay("cart_net.bit")
# AXI DMA or direct FINN driver
```

---

### Path B: hls4ml (Faster Prototype)

#### Step 1 — Train with QKeras
```python
from qkeras import QDense, quantized_bits
import tensorflow as tf

model = tf.keras.Sequential([
    QDense(64, kernel_quantizer=quantized_bits(4,0),
           activation=None, input_shape=(32,)),
    tf.keras.layers.Activation('relu'),
    QDense(32, kernel_quantizer=quantized_bits(4,0)),
    tf.keras.layers.Activation('relu'),
    QDense(4, kernel_quantizer=quantized_bits(4,0)),
])
```

#### Step 2 — Convert and Build
```python
import hls4ml

config = hls4ml.utils.config_from_keras_model(
    model, granularity='name', default_precision='ap_fixed<8,4>')

# Override all layers to 4-bit weights
for layer in config['LayerName']:
    config['LayerName'][layer]['Precision']['weight'] = 'ap_fixed<4,2>'
    config['LayerName'][layer]['Precision']['bias']   = 'ap_fixed<8,4>'

hls_model = hls4ml.converters.convert_from_keras_model(
    model,
    hls_config=config,
    output_dir='hls4ml_cart',
    backend='VivadoAccelerator',
    board='KV260',
    io_type='io_stream',    # streaming for real-time sensor input
)

hls_model.build(csim=False, synth=True, export=True)
```

The `VivadoAccelerator` backend for KV260 auto-generates an AXI-Stream interface and PYNQ driver.

---

## BRAM Budget Calculations

### KV260 Total BRAM
- **144 RAMB36E2** blocks × 36 Kbits = **5,184 Kbits = 648 KB**
- Each RAMB36 can be used as: 1× 36K, 2× 18K, or various port-width configurations
- Practical rule: FINN maps one weight matrix to one or more BRAMs depending on folding

### 4-bit Weight Storage Formula
```
bytes_for_weights = (num_weights × 4 bits) / 8
RAMB36_blocks_needed = ceil(bytes_for_weights / 4096)
  (4096 bytes = 32768 bits = ~90% usable of one 36Kbit RAMB36)
```

### Example: Compact MLP for Sensor Fusion (32 inputs)

| Layer | Shape | Weights | @ 4-bit | RAMB36 |
|---|---|---|---|---|
| FC1: 32→64 | 32×64 | 2,048 | 1,024 B | 1 |
| FC2: 64→64 | 64×64 | 4,096 | 2,048 B | 1 |
| FC3: 64→32 | 64×32 | 2,048 | 1,024 B | 1 |
| FC4: 32→4  | 32×4  | 128   | 64 B    | 1 |
| **Total** | | **8,320 weights** | **~4.1 KB** | **≤4 RAMB36** |

4 RAMB36 out of 144 available = **2.8% of BRAM**. Enormous headroom.

### Example: 1D-CNN for Lidar Time Series (128-point input)

| Layer | Shape | Weights | @ 4-bit | RAMB36 |
|---|---|---|---|---|
| Conv1D: 1→8, k=7 | 7×8 | 56 | 28 B | 1 |
| Conv1D: 8→16, k=5 | 5×16×8 | 640 | 320 B | 1 |
| Conv1D: 16→32, k=3 | 3×32×16 | 1,536 | 768 B | 1 |
| FC: 128→4 | 128×4 | 512 | 256 B | 1 |
| **Total** | | **~2,744 weights** | **~1.4 KB** | **≤4 RAMB36** |

### Activation/FIFO Buffer BRAM

FINN's streaming dataflow also uses BRAMs for inter-layer FIFOs. For a 4-layer MLP at 8-bit activations with depth-16 FIFOs:
- Each FIFO: ~16 × 64 bits = 1,024 bits ≈ fits many per RAMB36
- Estimate: 2–4 additional RAMB36 for FIFOs

### Total PL BRAM Budget

| Use | RAMB36 | KB |
|---|---|---|
| NN weights (4-bit MLP) | 4–8 | 18–36 |
| Activation FIFOs | 2–4 | 9–18 |
| AXI DMA buffers | 2–4 | 9–18 |
| Remaining available | **~128+** | **~576+** |

**Conclusion:** A sub-1 MB 4-bit model uses under 10% of KV260's BRAM. All weights fit on-chip with zero DDR traffic during inference, eliminating memory latency as a concern.

### DSP Usage for 4-bit Multiply-Accumulate

Each DSP58E2 can compute one 4-bit × 4-bit multiply per clock (packed or as standard MAC). For the example MLP above:
- FC1 at SIMD=4, PE=8: 32 DSPs active
- Full model: ~50–100 DSPs
- 100 DSPs out of 1,248 available = **8% DSP utilization** — very comfortable

---

## Vivado/Vitis HLS Synthesis Flow for Zynq UltraScale+

### Toolchain Requirements

| Tool | Version | Purpose |
|---|---|---|
| Vivado | 2022.1 or 2022.2+ | P&R, bitstream generation |
| Vitis HLS | 2022.1+ | HLS synthesis (included with Vivado) |
| PetaLinux | 2022.1+ | Custom Linux image |
| PYNQ | 3.0.1 | Python overlay framework |
| FINN | 0.9+ | NN dataflow synthesis |
| hls4ml | 0.7+ | NN HLS code generation |

### KV260 Target Part String
```
xck26-sfvc784-2LV-c
```
This exact string must be used in all Vivado/HLS projects. The `-2LV` is speed grade, `-c` is commercial temperature (carrier board); the SOM itself is `-1LI` industrial but `-2LV` is used for the kit.

### Synthesis Flow Summary

```
1. HLS Synthesis (Vitis HLS)
   - Input: C++/HLS code (from FINN or hls4ml)
   - Output: RTL (Verilog/VHDL) + timing estimates
   - Time: 5–20 min

2. IP Packaging
   - Wrap HLS output as Vivado IP core
   - Define AXI-Stream or AXI-Lite interfaces

3. Block Design (Vivado)
   - Instantiate Zynq PS (ZYNQ UltraScale+ IP)
   - Connect AXI Interconnect, DMA, your NN IP
   - Configure PS: enable HP0 port for DMA

4. Implementation (Vivado)
   - Synthesis: 10–20 min
   - Place & Route: 20–60 min
   - Timing closure: usually automatic for <200 MHz designs

5. Bitstream Generation
   - Generate .bit file and .hwh (hardware description for PYNQ)
   - Total flow time: 45–90 min on modern laptop/desktop
```

### PYNQ Integration

```python
from pynq import Overlay, allocate
import numpy as np

# Load overlay (bitstream + hardware description)
ol = Overlay('/home/xilinx/cart_inference/cart_net.bit')

# Allocate contiguous DMA buffers
in_buf  = allocate(shape=(32,), dtype=np.float32)
out_buf = allocate(shape=(4,),  dtype=np.float32)

# Inference (AXI DMA transfer to PL and back)
in_buf[:] = sensor_readings
ol.dma.sendchannel.transfer(in_buf)
ol.dma.recvchannel.transfer(out_buf)
ol.dma.sendchannel.wait()
ol.dma.recvchannel.wait()

decision = out_buf.argmax()  # 0=steer_left, 1=steer_right, 2=accel, 3=brake
```

---

## Community Resources & Links

### Official AMD/Xilinx

| Resource | URL |
|---|---|
| KV260 Product Page | `https://www.amd.com/en/products/system-on-modules/kria/k26/kv260-vision-starter-kit.html` |
| XCK26 SOM Datasheet | `https://www.amd.com/en/products/system-on-modules/kria/k26/k26c-select-som.html` |
| Kria Apps GitHub | `https://github.com/Xilinx/kria-apps-firmware` |
| Vitis AI (DPU path) | `https://github.com/Xilinx/Vitis-AI` |
| FINN GitHub | `https://github.com/Xilinx/finn` |
| FINN Documentation | `https://finn.readthedocs.io/en/latest/` |
| Brevitas (quantization) | `https://github.com/Xilinx/brevitas` |
| FINN-examples | `https://github.com/Xilinx/finn-examples` |
| PYNQ Official | `http://www.pynq.io/` |
| PYNQ KV260 Image | `https://github.com/Xilinx/Kria-PYNQ` |

### Community / Academic

| Resource | URL |
|---|---|
| hls4ml GitHub | `https://github.com/fastmachinelearning/hls4ml` |
| hls4ml Documentation | `https://fastmachinelearning.org/hls4ml/` |
| hls4ml Tutorials | `https://github.com/fastmachinelearning/hls4ml-tutorial` |
| QKeras (quantization for hls4ml) | `https://github.com/google/qkeras` |
| FINN Workshop Notebooks | `https://github.com/Xilinx/finn/tree/master/notebooks` |
| AMD Adaptive Computing Community | `https://community.amd.com/t5/adaptive-computing/ct-p/adaptive-computing` |
| Hackster.io KV260 Projects | `https://www.hackster.io/xilinx/products/kria-kv260-vision-ai-starter-kit` |
| AMD/Xilinx Forum | `https://support.xilinx.com/s/` |

### Key Papers

| Paper | Relevance |
|---|---|
| "FINN: A Framework for Fast, Scalable Binarized Neural Network Inference" (Umuroglu et al., FPGA 2017) | Foundation paper for FINN |
| "Fast inference of deep neural networks in FPGAs for particle physics" (Duarte et al., JINST 2018) | Foundation paper for hls4ml |
| "Compressing deep neural networks for efficient FPGA implementation" | Weight compression techniques |
| "Brevitas: Parametric Quantization in PyTorch" (Pappalardo, 2023) | Brevitas quantization library |

---

## Key Findings & Recommendations

### Summary Table

| Criterion | Assessment |
|---|---|
| **KV260 fit for 4-bit MLP** | Excellent — BRAM budget uses <10%, DSP uses <10% |
| **Power budget** | ✓ 8–12 W typical for active PL inference |
| **Latency** | ✓ FINN: 1–20 µs; hls4ml: 50–500 ns |
| **DDR-free inference** | ✓ All weights fit in BRAM (< 648 KB available) |
| **Real-time autonomous decisions** | ✓ 1,000–100,000 decisions/sec feasible |
| **Development complexity** | Medium–High (Vivado required, 60–90 min builds) |
| **Community support** | Strong — AMD backs both FINN and PYNQ directly |

### Recommended Architecture for Golf Cart

1. **Model:** 4-bit INT4 MLP, 32→64→64→4 architecture
   - Inputs (32): GPS delta, IMU (6-axis), wheel encoders, ultrasonic distance sensors, lidar bins
   - Outputs (4): steer_left, steer_right, accelerate, brake

2. **Framework:** Start with **hls4ml** for first prototype (simpler), then migrate to **FINN** for production (better BRAM packing, streaming dataflow).

3. **Memory strategy:** `mem_mode="const"` in FINN — zero DDR traffic during inference.

4. **Clocking:** 100 MHz PL clock (10 ns period) — conservative and easy to close timing.

5. **PS role:** ARM Cortex-A53 runs Linux + path planning + sensor I/O management; PL handles only the neural inference kernel.

6. **Latency target:** < 10 µs end-to-end (sensor data in → decision out via AXI DMA). This is 100× faster than any mechanical actuation time (steering motor, brake solenoid), giving ample margin.

7. **Power target:** PL inference ~4–6 W + PS Linux ~3–4 W = **~8–10 W total** — within budget.

### Risks and Watch Points

- **Vivado license:** Full Vivado required (not WebPACK free tier) for XCK26 P&R. AMD provides free node-locked licenses for Kria KV260 — register at AMD's licensing portal.
- **FINN build time:** Each bitstream takes 45–90 min. Plan build infrastructure early. Use AMD's pre-built FINN examples to validate the flow before custom models.
- **QKeras ↔ hls4ml version pinning:** hls4ml 0.7.x requires specific QKeras and TensorFlow versions. Use the official `environment.yml` from the hls4ml repo.
- **AXI DMA latency:** PYNQ's Python-side DMA adds ~50–200 µs overhead per call due to OS scheduling. For hard real-time (<100 µs decision loop), bare-metal or RTOS on the R5F processor is preferable over the A53 Linux path.
- **Folding configuration:** FINN's folding parameters require manual tuning. Under-folded models miss timing; over-folded models overflow BRAM. Start from FINN's auto-folding, then tune.

---

*All URLs were current as of August 2025 knowledge cutoff. Verify AMD product URLs as the amd.com/xilinx.com domain consolidation was ongoing.*

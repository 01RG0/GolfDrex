# FPGA Language Comparison — GolfDrex / AMD Kria KV260

**Project context:** Autonomous golf cart safety system on Zynq UltraScale+ (KV260).
Key PL blocks: AEB FSM (4-state), CAN priority arbiter, timestamp counter, glue logic
around FINN-generated neural-network IP cores.

*Date: 2026-12-24 | Toolchain target: Vivado 2023.x / Vitis HLS 2023.x*

---

## 1. Languages at a Glance

| Language | Paradigm | Native toolchain input | Generated output |
|---|---|---|---|
| VHDL | RTL (structural/behavioral) | Vivado (native) | — |
| SystemVerilog | RTL + verification | Vivado (native) | — |
| Verilog (classic) | RTL (behavioral) | Vivado (native) | — |
| Vitis HLS (C/C++) | Algorithmic → RTL | Vivado (IP export) | Verilog/VHDL RTL |
| Chisel (Scala) | Hardware construction | Vivado (via FIRRTL→SV) | SystemVerilog |
| Amaranth (Python) | Hardware construction | Vivado (via Yosys or manual) | Verilog |
| FINN IR (QONNX graph) | Dataflow graph → HLS | Vivado (stitched IP) | Vitis HLS C++ → RTL |

---

## 2. Detailed Criteria Matrix

### 2.1 Vivado Toolchain Integration

| Language | Integration level | Notes |
|---|---|---|
| VHDL | ★★★★★ Native | First-class synthesis, simulation, IP packager |
| SystemVerilog | ★★★★★ Native | Full synthesis support; some SV constructs simulation-only |
| Verilog | ★★★★★ Native | Subset of SystemVerilog; Vivado treats them identically |
| Vitis HLS | ★★★★☆ Native (IP flow) | HLS project → exported RTL IP, then dropped into block design |
| Chisel | ★★★☆☆ Workaround | Generate `.sv` with `firtool`/`circt`, then import to Vivado; no direct flow |
| Amaranth | ★★☆☆☆ Manual | Generates Verilog via its own backend; Yosys can target Xilinx but Vivado is preferred; must import generated files |
| FINN IR | ★★★★☆ Automated | `finn.build()` stitches everything into a Vivado project automatically; user touches neither |

**Bottom line:** VHDL / SystemVerilog / Verilog are drop-in. Chisel and Amaranth work
but require an extra build step. FINN manages its own Vivado project internally.

---

### 2.2 AEB FSM (4-state: IDLE → WARN → BRAKE → FAULT)

| Language | Effort | Quality notes |
|---|---|---|
| VHDL | Medium | `TYPE state_t IS (IDLE,WARN,BRAKE,FAULT)` — clean, synthesises perfectly |
| SystemVerilog | Low | `typedef enum logic [1:0] {...} state_t` — 15–20 lines, idiomatic |
| Verilog | Low-Med | Requires manual `localparam` — 25–30 lines, works fine |
| Vitis HLS | Medium-High | Overkill; FSM via `#pragma HLS INTERFACE`+state variable; adds latency port overhead |
| Chisel | Low (if team knows Scala) | `ChiselEnum` + `switch(state)` — elegant but requires Scala toolchain |
| Amaranth | Low (if team knows Python) | `m.d.sync += state.eq(...)` — Pythonic, but adds extra build step |
| FINN IR | ✗ Not applicable | FINN generates inference kernels, not control FSMs |

**Verdict for AEB FSM:** SystemVerilog. 15 lines, native Vivado, easy to simulate.

---

### 2.3 CAN Priority Arbiter (Verilog mux module)

This is a pure combinational priority encoder: 8 message slots → highest-ID wins.

| Language | Effort | Notes |
|---|---|---|
| VHDL | Medium | Priority logic in `PROCESS` with `ELSIF`; verbose but correct |
| SystemVerilog | Low | `always_comb` + `priority if` — cleaner than VHDL for mux logic |
| Verilog | Low | `always @(*)` — equivalent to SV `always_comb`; fine for a mux |
| Vitis HLS | Low | Trivial in C++; but HLS overhead (AXI-Stream ports, pipeline pragma) is wasted on a 8-input mux |
| Chisel/Amaranth | Medium | Works; Scala/Python overhead for a 10-line mux is not worth it |

**Verdict for CAN arbiter:** Plain Verilog or SystemVerilog. A 10-line `always_comb`
block. Vitis HLS brings unnecessary interface overhead to a pure-combinational module.

---

### 2.4 PL Timestamp Counter (64-bit free-running, AXI-lite read)

| Language | Effort | Notes |
|---|---|---|
| VHDL / SV / Verilog | Low | 5-line counter + AXI-lite register slice; use Xilinx AXI GPIO IP or hand-write in Verilog |
| Vitis HLS | Low-Med | C++ counter with AXI-lite export — reasonable; generates clean AXI-lite slave |
| Chisel/Amaranth | Low | Could work; not worth toolchain setup cost |

**Verdict:** Hand-written Verilog (or reuse Xilinx AXI Slave template). Alternatively,
Vitis HLS is acceptable if the team is already in the HLS flow for other blocks.

---

### 2.5 FINN Integration

FINN (Flexible Accelerator for Neural Networks) operates as follows:

```
Brevitas (PyTorch QAT)
    → export QONNX graph
    → finn.build() transforms
    → per-layer Vitis HLS C++ templates (from finn-hlslib)
    → Vivado HLS synthesis → RTL
    → IP-stitcher assembles a block design
    → outputs: bitstream + driver
```

**What language does FINN generate?**
FINN's `finn-hlslib` library is **Vitis HLS C++** (`.cpp`/`.h` templates).
The final IP cores exposed to the user are standard RTL (Verilog/VHDL) AXI-Stream
interfaces. FINN wraps everything into a Vivado IP-integrator block design.

**Mixing hand-written RTL with FINN IP:**

| Approach | Feasibility | Method |
|---|---|---|
| AXI-Stream glue in Verilog | ★★★★★ | Standard: add your `.v`/`.sv` to the FINN-generated Vivado project as custom IP |
| Vitis HLS custom layer | ★★★★☆ | Add custom HLS IP via `finn.custom_op` or post-build Vivado insertion |
| Replace FINN's top-level | ★★☆☆☆ | Possible but breaks FINN's driver generation |

**Recommended pattern:** Let FINN own its block design. Add your AEB FSM, CAN arbiter,
and timestamp counter as separate Vivado IP blocks that share the AXI interconnect.
They talk to FINN IP via shared AXI-Lite registers or AXI-Stream FIFO — no FINN
internals touched.

FINN tutorials (finn-examples repo, `build_dataflow_*`) all use Python for the
build script and Vitis HLS for custom operators. The surrounding glue in those
examples is Verilog/SystemVerilog.

---

### 2.6 Simulation and Testbench Support

| Language | Testbench style | Waveform viewer | Notes |
|---|---|---|---|
| VHDL | VHDL testbench | Vivado Sim / ModelSim | Strong; verbose TB |
| SystemVerilog | SV testbench / UVM | Vivado Sim / GTKWave | Best-in-class; `$display`, `$dumpvars` work |
| Verilog | Verilog testbench | Vivado Sim / GTKWave / Icarus | Simplest; Icarus Verilog is free and excellent |
| Vitis HLS | C++ co-simulation | Vitis HLS simulator | Built-in; waveforms via Vivado after HLS sim |
| Chisel | ScalaTest unit tests | GTKWave (via VCD dump) | Requires sbt + chiseltest |
| Amaranth | Python + pysim | GTKWave (VCD) | Very nice for fast iteration |
| FINN | Python testbench via `finn.core` | N/A for individual layers | Integration test only |

**For GTKWave:** Verilog (`$dumpfile`/`$dumpvars`) and SystemVerilog dump VCD natively.
Icarus Verilog (`iverilog` + `vvp`) is free, Windows-compatible, and pairs directly
with GTKWave — zero Vivado license needed for unit tests.

---

### 2.7 Learning Curve (Team: strong C++, strong Python, no HDL)

| Language | C++ familiarity helps? | Python familiarity helps? | Time-to-first-module |
|---|---|---|---|
| VHDL | No | No | 3–5 days (strict typing, `STD_LOGIC`, port maps) |
| SystemVerilog | Moderate (similar syntax) | No | 1–2 days for RTL subset |
| Verilog | Moderate | No | 1 day for combinational; 2 days for clocked |
| Vitis HLS | Yes (direct C++) | No | 0.5–1 day (C++ with pragmas) |
| Chisel | Somewhat (JVM/Scala) | No | 1 week (Scala + Chisel abstractions) |
| Amaranth | No | Yes (Python) | 2–3 days |
| FINN IR | Yes (Python API) | Yes | 0 extra days (purely Python build scripts) |

**Key insight:** The team can write Vitis HLS immediately — it is C++ with `#pragma`
annotations. Verilog/SystemVerilog has C-like syntax but different semantics (concurrent
assignment, always blocks, non-blocking `<=`). VHDL is the steepest climb and
offers no advantage for this project.

---

### 2.8 Community, Tutorials, AMD KV260 Examples

| Language | AMD/Xilinx docs | KV260-specific | Community size |
|---|---|---|---|
| VHDL | Full | Yes (older) | Large, academic |
| SystemVerilog | Full | Yes | Very large, industry |
| Verilog | Full | Yes | Very large |
| Vitis HLS | Full (UG902) | Yes (Vitis tutorials) | Large, growing |
| Chisel | None official | None | Medium, academic |
| Amaranth | None official | None | Small, hobbyist |
| FINN | finn-examples on GitHub | finn-examples/kv260 branch | Small but active |

FINN's `finn-examples` repository has a dedicated KV260 target (`KV260_bnn_pynq`
and updated targets). Its build scripts are Python, generated kernels are HLS C++,
integration glue is Verilog.

---

### 2.9 Synthesis Quality (Resource Utilization and Timing)

For the blocks in this project (FSM, arbiter, counter):

- **Hand-written Verilog/SystemVerilog:** Vivado synthesises these to minimal LUT/FF
  with predictable timing. A 4-state FSM uses ~4 FFs and 10–15 LUTs.
- **Vitis HLS (C++ → RTL):** Adds interface overhead (AXI-Lite slave ~200 LUTs).
  Acceptable for the timestamp counter (needs AXI-Lite anyway), overkill for a mux.
- **Chisel/Amaranth generated SV/Verilog:** Quality matches hand-written; Vivado
  sees identical RTL after generation. The build chain adds latency, not area.
- **FINN IP cores:** Highly optimised (folding, bit-serial arithmetic); resource
  usage depends on network topology, not language choice.

---

## 3. Comparison Summary Table

| Criterion | VHDL | SystemVerilog | Verilog | Vitis HLS | Chisel | Amaranth | FINN IR |
|---|:---:|:---:|:---:|:---:|:---:|:---:|:---:|
| Vivado native support | ✅ | ✅ | ✅ | ✅* | ⚠️ | ⚠️ | ✅* |
| AEB FSM ease | ⚠️ | ✅ | ✅ | ⚠️ | ✅ | ✅ | ✗ |
| CAN arbiter ease | ⚠️ | ✅ | ✅ | ⚠️ | ✅ | ✅ | ✗ |
| Timestamp counter ease | ⚠️ | ✅ | ✅ | ✅ | ✅ | ✅ | ✗ |
| FINN glue language | ✅ | ✅ | ✅ | ✅ | ⚠️ | ⚠️ | n/a |
| GTKWave/simulation | ✅ | ✅ | ✅ | ⚠️ | ✅ | ✅ | ✗ |
| C++ team ramp-up | ❌ | ⚠️ | ⚠️ | ✅ | ❌ | ⚠️ | ✅ |
| Python team ramp-up | ❌ | ❌ | ❌ | ⚠️ | ❌ | ✅ | ✅ |
| KV260 examples | ⚠️ | ✅ | ✅ | ✅ | ❌ | ❌ | ✅ |
| Synthesis quality | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ |

`*` = native via IP export, not direct RTL file
`⚠️` = works with caveats or medium effort
`❌` = poor fit or no support

---

## 4. Recommendations

### 4.1 Primary Language: Verilog (classic) for all RTL blocks

**Use Verilog for:** AEB FSM, CAN arbiter, timestamp counter, all glue logic.

Rationale:
- Fully native to Vivado — no extra tools.
- C-like syntax is the shortest jump for a C++ team.
- Free simulation with Icarus Verilog (`iverilog`) + GTKWave — zero tooling friction.
- All AMD/Xilinx FINN glue examples are Verilog.
- SystemVerilog is a strict superset; files can be upgraded later when the team is ready.
- VHDL offers no advantages here and would slow the team by 3–5 days on syntax alone.

### 4.2 Upgrade path: adopt SystemVerilog syntax incrementally

One specific SV feature is worth adopting immediately:
```systemverilog
typedef enum logic [1:0] {IDLE, WARN, BRAKE, FAULT} aeb_state_t;
```
This is legal in Vivado synthesis and makes the AEB FSM self-documenting.
Everything else stays plain Verilog until the team is comfortable.

### 4.3 Vitis HLS: use for the timestamp counter AXI-lite slave only

The timestamp counter needs an AXI-lite slave register to be readable from PS.
Vitis HLS generates that interface from 10 lines of C++:
```cpp
void ts_counter(hls::stream<ap_uint<64>>& ts_out) {
    #pragma HLS INTERFACE s_axilite port=return bundle=CTRL
    static ap_uint<64> count = 0;
    ts_out.write(count++);
}
```
This is worth it here because the team already knows C++ and the AXI-lite boilerplate
in hand-written Verilog is ~100 lines.

**Do not use Vitis HLS for:** AEB FSM or CAN arbiter — the HLS interface overhead
is wasted on pure-control logic.

### 4.4 FINN: treat as a black box — do not modify its generated HDL

FINN generates Vitis HLS C++ and stitches IP via Python. The correct integration
pattern is:

```
Your Verilog IP (AEB, CAN, counter)
    → packaged as Vivado custom IP
    → added to FINN's post-build Vivado project
    → connected via AXI interconnect
    → NOT inside FINN's dataflow graph
```

If you need a custom neural-network layer (e.g., custom post-processing), implement
it as a FINN `CustomOp` in Python/HLS — not by touching FINN's output RTL.

### 4.5 Chisel and Amaranth: skip for this project

Both are good tools but add toolchain complexity (JVM+sbt or Python venv + build step)
with zero functional benefit for 3 simple blocks. Skip them.

---

## 5. Minimum Viable HDL Knowledge

What the team actually needs to learn, in order:

### Week 1 — Verilog fundamentals (C++ team, ~8 hours)

| Concept | Why needed | C++ analogy |
|---|---|---|
| `module` / `endmodule` | Every block is a module | `class` declaration |
| `input` / `output` wire | Port directions | Function arguments |
| `always @(posedge clk)` | Clocked logic | Interrupt handler / thread |
| Non-blocking `<=` | Clocked assignment | (no direct analogy — must learn) |
| `assign` | Combinational wire | `const` expression |
| `parameter` | Generic / constant | `template<int N>` |
| `$display` / `$dumpvars` | Debug print / GTKWave | `printf` / perf trace |

**Key mental shift from C++:** In Verilog, all `always` blocks run *concurrently*,
not sequentially. Code inside `always @(posedge clk)` is not executed once — it
describes hardware that evaluates every clock edge. This is the single hardest
concept to internalise.

### Week 1 also — 3 specific patterns for this project

**Pattern 1: 4-state FSM** (AEB)
```verilog
module aeb_fsm (
    input  wire clk, rst_n,
    input  wire obstacle_near, obstacle_gone,
    output reg  [1:0] brake_cmd
);
    localparam IDLE=2'd0, WARN=2'd1, BRAKE=2'd2, FAULT=2'd3;
    reg [1:0] state;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) state <= IDLE;
        else case (state)
            IDLE:  state <= obstacle_near ? WARN  : IDLE;
            WARN:  state <= obstacle_near ? BRAKE : IDLE;
            BRAKE: state <= obstacle_gone ? IDLE  : BRAKE;
            FAULT: state <= FAULT; // latch until hard reset
        endcase
    end
    assign brake_cmd = state;
endmodule
```

**Pattern 2: Priority arbiter** (CAN)
```verilog
module can_arbiter #(parameter N=8) (
    input  wire [N-1:0] req,
    output wire [$clog2(N)-1:0] grant
);
    // priority encoder: lowest index wins (highest CAN priority = lowest ID)
    integer i;
    reg [$clog2(N)-1:0] g;
    always @(*) begin
        g = 0;
        for (i = N-1; i >= 0; i = i-1)
            if (req[i]) g = i[$clog2(N)-1:0];
    end
    assign grant = g;
endmodule
```

**Pattern 3: 64-bit counter with AXI-lite read** → use Vitis HLS (see §4.3).

### Week 2 — Vivado IP flow (4 hours)

1. Create a new Vivado project targeting `xck26-sfvc784-2LV-c` (KV260 part).
2. Add `.v` source files. Run Synthesis → check timing/resources.
3. Package a module as custom IP: Tools → Create and Package New IP.
4. Open FINN's generated block design, add your IP, connect AXI.
5. Generate bitstream. Use PYNQ or Vitis to load it.

### Week 3 — Testbench with Icarus + GTKWave (2 hours)

```bash
# Install: iverilog (free) + gtkwave
iverilog -o sim aeb_fsm_tb.v aeb_fsm.v
vvp sim                        # runs simulation, writes aeb_fsm.vcd
gtkwave aeb_fsm.vcd            # view waveforms
```

This loop (edit → simulate → waveform) runs in seconds with no Vivado license.
Only run Vivado synthesis when you need resource/timing numbers.

---

## 6. Final Decision Matrix for This Project

| Block | Language | Tool | Rationale |
|---|---|---|---|
| AEB FSM | Verilog | Vivado synthesis + Icarus sim | 20 lines, native, fast iteration |
| CAN priority arbiter | Verilog | Vivado synthesis + Icarus sim | 10 lines, combinational mux |
| PL timestamp counter | Vitis HLS (C++) | Vitis HLS → Vivado IP | AXI-lite slave for free |
| FINN inference core | Python (build) + HLS (auto) | finn.build() | Black box, do not touch |
| AXI glue / address decode | Verilog | Vivado block design | Standard Xilinx interconnect IP |
| Testbenches | Verilog | Icarus Verilog + GTKWave | Free, fast, no license |

**Single answer to "what HDL do we learn":**
> Learn Verilog for RTL blocks, use C++ (Vitis HLS) for AXI-interfaced compute
> blocks, and let FINN generate everything neural-network-related.
> You need to be fluent in exactly: `module`, `always @(posedge clk)`, `<=`,
> `assign`, `case`, `parameter`. That is the whole vocabulary for this project.

---

## 7. Sources and References

- AMD FINN documentation: https://finn.readthedocs.io/en/latest/
- finn-examples (KV260 targets): https://github.com/Xilinx/finn-examples
- Vitis HLS UG902: https://docs.xilinx.com/r/en-US/ug902-vivado-high-level-synthesis
- Icarus Verilog: http://iverilog.icarus.com/
- AMD KV260 product page (xck26): https://www.amd.com/en/products/system-on-modules/kria/k26/kv260-vision-starter-kit.html
- Amaranth HDL: https://amaranth-lang.org/docs/amaranth/latest/
- Chisel: https://www.chisel-lang.org/

*Note: Web search was attempted but returned no results in this session.
Findings are based on training-data knowledge of FINN 0.9/0.10, Vivado 2023.x,
and Vitis HLS 2023.x, which is current as of August 2025.*

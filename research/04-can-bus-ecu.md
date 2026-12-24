# CAN Bus & ECU Integration Research
**Project:** Autonomous Golf Cart — Kria KV260  
**Date:** 2026-12-24  
**Scope:** CAN bus protocol, ECU reverse engineering, FPGA CAN controller, priority arbitration, physical layer, SocketCAN, and safety architecture.

---

## Golf Cart ECU CAN Protocol Research

### Industry Landscape

Golf carts fall into two electrical generations:

| Generation | Typical brands / models | Control bus |
|---|---|---|
| Legacy (pre-2010) | Club Car DS, E-Z-GO TXT, Yamaha G-series | Analog potentiometer or CAN-less serial |
| Modern (2010–present) | Club Car Precedent/Onward, E-Z-GO RXV, Yamaha Drive2 | CAN 2.0B at 250 kbps or 500 kbps |

**Club Car Precedent / IQ System**  
The Precedent uses the Club Car IQ (Integrated Quiet) electronics architecture. The motor controller (Curtis 1510/1515 or Alltrax XCT series for aftermarket) communicates over a 2-wire CAN bus. Known details from service documentation and community research:

- Bus speed: **250 kbps** (confirmed in Alltrax XCT48400IQ documentation)
- Key frame types identified in community sniffing sessions:
  - **Throttle demand** — typically broadcast by the MCOR (Motor Controller Output Regulator) pot unit; observed ID range `0x200–0x280` depending on firmware version. Payload byte 0 = throttle %, byte 1 = direction (0x00 = forward, 0x01 = reverse).
  - **Speed feedback** — motor controller broadcasts RPM and current; community-observed around `0x380–0x3A0`.
  - **BMS/SOC frame** — 48 V pack status, cell voltages; observed near `0x600` (varies).
- No official Club Car CAN DBC file is public. Data above is inferred from hobbyist CAN sniffing using `candump` / CSS Electronics loggers.

> **Warning:** Treat all community-reverse-engineered IDs as unverified. Always sniff your specific chassis before commanding any actuator. Wrong frame injection on a live ECU can damage motor controllers.

**E-Z-GO RXV / TXT**  
E-Z-GO uses a proprietary CAN variant (sometimes labelled "EZ-CAN") at 250 kbps. The RXV has an on-board Vehicle Control Unit (VCU) accessible via a 4-pin Molex diagnostic connector under the seat. Community reports (Cartaholics Golf Cart Forum) note:

- Diagnostic mode accessible via `0x7DF` broadcast (ISO 15765-2 / UDS), consistent with generic OBD-II-style UDS services.
- Throttle command reportedly on `0x100` with 2-byte signed integer (0 = idle, positive = forward, negative = regen braking).
- Steering on RXV (electric power steering optional): observed `0x150`, 2-byte angle ± from center.

**Yamaha Drive2 / AC Drive**  
Yamaha uses an Hitachi AC motor with an internal CAN node. Less public data exists. The service manual (available from dalmanuals.com) references a 500 kbps CAN for the Drive2 AC variant. Hobbyist projects have sniffed the drive bus but no clean DBC has been published.

### Recommended First Steps for Reverse Engineering Your Cart

1. **Identify the ECU/controller part number** — photograph sticker, search Alltrax/Curtis/Hitachi datasheet to find whether a DBC or CANopen object dictionary exists.
2. **Passive sniff before transmitting** — connect a USB-CAN adapter (Kvaser, PEAK, or CSS Electronics CANedge2) in listen-only mode. Run `candump -l can0` for 15–30 minutes of normal operation (key-on, throttle press, forward/reverse selection).
3. **Annotate with physical stimulus** — in the candump log, mark timestamps when you pressed the throttle, applied brakes, shifted direction. Correlate changing byte values to stimulus = candidate frames.
4. **DBC construction** — use SavvyCAN or cantools (Python) to build an initial DBC file from annotated logs.
5. **Confirm with write** — only after passive analysis, attempt to replay identified frames in a bench test with wheels off the ground.

### Useful Tools and References

- CSS Electronics CAN bus sniffer / reverse engineering guide: https://www.csselectronics.com/pages/can-bus-sniffer-reverse-engineering
- Reverseengineer.net CAN bus workflow: https://reverseengineer.net/can-bus-reverse-engineering-automotive-ecu/
- SavvyCAN open-source DBC editor: https://www.savvycan.com/
- Alltrax XCT48400IQ (Club Car IQ replacement): https://alltraxinc.com/product/xct48400iq/
- E-Z-GO & Club Car service PDFs: https://dalmanuals.com/collections/golf-cart-service-manuals
- Cartaholics Golf Cart Forum (community sniffing data): https://cartaholics.com/forums/
- CAN_Commander toolkit (ESP32 + Flipper Zero): https://github.com/MatthewKuKanich/CAN_Commander

---

## CAN Controller Options on Kria KV260

The KV260 (Zynq UltraScale+ XCK26 SoC) has CAN capability in two places: the **PS (Processing System) hardened CAN-FD controllers** and the **PL (Programmable Logic) where a soft IP core can be instantiated**.

### Option A — PS Hard CAN-FD Controllers (Recommended for Simplicity)

The Zynq UltraScale+ MPSoC includes **two hard CAN-FD controllers** (CAN0 and CAN1) built into the PS. These are exposed via MIO pins and routed to the KV260 carrier through connectors.

**Key facts:**
- Supports CAN 2.0B and CAN-FD (ISO 11898-1:2015)
- Max arbitration-phase baud rate: 1 Mbps (CAN 2.0B); data phase up to 5 Mbps (CAN-FD)
- Linux driver: `xilinx_can` in mainline kernel (CONFIG_CAN_XILINXCAN)
- Exposed as `can0` / `can1` SocketCAN interfaces after enabling via device tree

**Enabling on KV260 (device tree excerpt):**
```dts
&can0 {
    status = "okay";
    pinctrl-names = "default";
    pinctrl-0 = <&pinctrl_can0_default>;
};
```

The KR260 (sister board) has CAN routed to its DB9 connectors; on the KV260 the CAN MIO signals appear on the Raspberry Pi HAT connector (MIO38/39 for CAN1). An external TJA1050 or TJA1042T/3 transceiver is still required between the MIO LVTTL TX/RX and the physical CAN_H/CAN_L differential pair.

**Reference:**  
- AMD/Xilinx adaptive support: KR260 CAN0 and CAN1 configuration — https://adaptivesupport.amd.com/s/question/0D54U00007ZGgVUSA1/kr260-add-can0-and-can1
- Xilinx Wiki Linux CAN driver — https://xilinx-wiki.atlassian.net/wiki/spaces/A/pages/18842496/Linux+CAN+driver

### Option B — PL AXI CAN Soft IP Core

The **LogiCORE AXI CAN** (product guide DS791 / PG088) is a soft IP core that connects to the AXI4-Lite bus on the PL side of the Zynq. Use this when you need the FPGA fabric to perform frame packing/unpacking and priority arbitration in hardware before handing frames to the PS.

**AXI CAN features (DS791):**
- CAN 2.0B only (not CAN-FD); for CAN-FD on PL use LogiCORE AXI CAN-FD (PG223)
- 32-frame TX FIFO + 64-frame RX FIFO
- Acceptance filter: ID mask + ID value
- Interrupt on TX complete, RX not empty, error, arbitration loss
- Operational modes: Normal, Sleep, Loopback (self-test), Snoop (listen-only)
- AXI4-Lite register interface; Linux driver `xilinx_can` supports both PS and PL flavors

**Instantiation in Vivado:**
1. Add `axi_can` IP from IP Catalog
2. Connect `S_AXI` to the AXI interconnect (from `M_AXI_HPM0_LPD` on KV260 for PL↔PS communication)
3. Connect `can_tx` / `can_rx` to FPGA pins connected to the transceiver
4. Set baud rate prescaler for 250 kbps or 500 kbps
5. Export hardware XSA, build PetaLinux with device tree node for the AXI CAN

**Third-party CAN-FD PL IP:**  
LogicTronix offers `AXI_CAN_FD` (PGL202) for CAN-FD if the ECU uses FD frames:
- https://logictronix.com/wp-content/uploads/2025/01/LogicTronix_AXI_CAN_FD_IP_PGL202_Document-v2.0.pdf

### Option C — External MCP2515 via SPI (Fallback / Prototype)

The MCP2515 is a standalone CAN 2.0B controller that connects over SPI. Combined with a TJA1050 transceiver, this is a cheap and well-documented module.

**Pros:** Plug-in module ~$5, abundant code examples, 3.3 V / 5 V-compatible with level shifter  
**Cons:** SPI round-trip adds ~1–2 µs latency per frame; no CAN-FD; not suitable for hard real-time PL arbitration logic

**Wiring summary:**
```
Zynq PS SPI → MCP2515 (SPI: SCK, MOSI, MISO, CS, INT)
MCP2515 TX/RX → TJA1050 (5 V logic; use 3.3 V→5 V level shifter on SCK/MOSI/CS)
TJA1050 CANH/CANL → twisted pair bus
```
Reference: https://github.com/yasir-shahzad/MCP2515-CAN-Bus-Module  
Module guide: https://www.partvane.com/blog/mcp2515-with-tja1050-can-guide/

### Recommendation

For the autonomous golf cart:
- **Short path:** Use PS CAN0/CAN1 hard controllers → Linux SocketCAN → ROS2 `ros2_socketcan`. Minimal FPGA work.
- **Target architecture (matches project spec):** Instantiate `axi_can` or `axi_canfd` on PL. Write a Verilog priority arbiter module that sits between the four command sources (E-Stop, AEB, GolfDrex, Mission Planner) and the AXI CAN TX FIFO. The PS receives RX frames via AXI interrupt and publishes to ROS2.

---

## Priority Arbitration Implementation

### How CAN Arbitration Works

CAN uses non-destructive bitwise arbitration: every transmitter simultaneously puts its identifier on the bus bit-by-bit. Because dominant (0) overwrites recessive (1), the transmitter with the **lowest numerical identifier wins** without corrupting the winning frame. Losers silently back off and retry. This is entirely in-hardware — no software arbitration needed for simple priority ordering between unrelated nodes.

**Key rule:** Assign IDs such that lower = higher priority.

| Priority level | Source | Suggested CAN ID | Comment |
|---|---|---|---|
| 0 (highest) | E-Stop | `0x001` | Must beat everything |
| 1 | Fixed-Logic AEB | `0x010` | Automatic emergency braking |
| 2 | GolfDrex AI | `0x100` | AI throttle/steer commands |
| 3 | Mission Planner | `0x200` | High-level waypoint velocity |

> With this scheme, if the E-Stop node and AI node both attempt to transmit in the same bit-time, `0x001` will always win arbitration in hardware — no FPGA logic needed to enforce this specific ordering.

Reference: https://www.ni.com/docs/en-US/bundle/ni-xnet/page/can-identifiers-and-message-priority.html  
Reference: https://www.hms-networks.com/tech-blog/blogpost/hms-blog/2024/06/18/what-is-can-arbitration-and-how-does-this-work

### FPGA-Side Arbitration Logic (For Same-Node Mux)

When all four sources are within the same FPGA fabric (not separate CAN nodes), hardware CAN arbitration does not apply — a single AXI CAN controller serializes frames from one point. You need an explicit mux/arbiter in Verilog.

**Recommended pattern — strict-priority round-robin mux:**

```verilog
// Priority: 0=ESTOP, 1=AEB, 2=GOLFDEX, 3=MISSION
// Output: one frame per clock to TX FIFO
module can_arbiter (
    input  wire        clk, rst_n,
    // Input valid/ready per source
    input  wire [3:0]  src_valid,
    output reg  [3:0]  src_ready,
    // Frame data (ID + DLC + 8 bytes data) — one hot muxed to output
    input  wire [95:0] src_frame [3:0],
    output reg  [95:0] out_frame,
    output reg         out_valid,
    input  wire        out_ready
);
    integer i;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            out_valid <= 0; src_ready <= 0;
        end else if (!out_valid || out_ready) begin
            out_valid <= 0;
            src_ready <= 0;
            // strict priority: lowest index wins
            for (i = 3; i >= 0; i = i - 1) begin
                if (src_valid[i]) begin
                    out_frame <= src_frame[i];
                    out_valid <= 1;
                    src_ready[i] <= 1;
                end
            end
        end
    end
endmodule
```

> This loop evaluates all four sources; the last write wins, so `i=0` (E-Stop) always overrides lower-priority sources set by higher `i` iterations. Add an E-Stop override register that freezes `src_valid[2:3]` = 0 when E-Stop is asserted.

**E-Stop interlock register (PS-writable, PL-enforced):**
```verilog
// PS writes estop_active via AXI-Lite GPIO
assign src_valid_gated[0] = src_valid[0];           // E-Stop always passes
assign src_valid_gated[1] = src_valid[1];           // AEB always passes
assign src_valid_gated[2] = src_valid[2] & ~estop_active; // AI blocked on E-Stop
assign src_valid_gated[3] = src_valid[3] & ~estop_active; // Mission blocked on E-Stop
```

### Message Timeout / Watchdog Logic

Each source must emit a heartbeat at a fixed interval (e.g., 100 ms). If the FPGA arbiter does not see a valid frame from a source within 2× the expected period, it asserts `src_timeout[i]` and either:
- Substitutes a safe "zero velocity, hold brakes" frame, or
- Routes that source to a fault state and falls back to the next priority level.

```verilog
// 100 ms timeout counter at 100 MHz = 10_000_000 cycles
parameter TIMEOUT = 10_000_000;
reg [23:0] watchdog [3:0];
always @(posedge clk) begin
    for (i = 0; i < 4; i++) begin
        if (src_valid[i]) watchdog[i] <= 0;
        else watchdog[i] <= watchdog[i] + 1;
        src_timeout[i] <= (watchdog[i] >= TIMEOUT);
    end
end
```

---

## Physical Layer Wiring Guide

### Cable Specification (ISO 11898-2)

| Parameter | Specification |
|---|---|
| Cable type | Twisted pair, min 1 twist per 25 mm |
| Characteristic impedance | 120 Ω ± 10% |
| DC resistance (per conductor) | ≤ 60 mΩ/m (22 AWG) |
| Shield | Optional; use drain wire if shielded, connect at one end only |
| Max bus length @ 250 kbps | 250 m |
| Max bus length @ 500 kbps | 100 m |
| Max stub length | ≤ 0.3 m per node |

### Termination Resistors

- Place one **120 Ω, 0.25 W** resistor at each **physical end** of the trunk.
- Two resistors in parallel = 60 Ω bus load, which is what CAN transceivers are designed to drive.
- Nodes tapped mid-bus should use short (<0.3 m) stubs with **no termination** at the stub.
- Quick test: disconnect all power, measure resistance between CAN_H and CAN_L — should read ~60 Ω.

Reference: https://www.csselectronics.com/pages/can-bus-sniffer-reverse-engineering (termination section)

### Connector Pinout (Standard DB9 / DeviceNet)

| Pin | Signal |
|---|---|
| 2 | CAN_L |
| 7 | CAN_H |
| 3 | GND (optional drain) |
| 9 | CAN_V+ (optional 24 V bus power) |

For golf cart integration, use whatever connector the ECU exposes. If cutting into an existing harness, wire colour codes: **CAN_H = orange**, **CAN_L = orange/black** (Club Car convention; verify with your service manual).

### Transceiver Selection

| Part | Vcc | Features | Use case |
|---|---|---|---|
| TJA1050 | 5 V | Basic ISO 11898, slope control | Bench prototype, MCP2515 modules |
| TJA1042T/3 | 3.3 V / 5 V | Partial networking, standby | Low-power nodes |
| TJA1057G/TK | 3.3 V | 5 Mbps CAN-FD, AEC-Q100 | Production CAN-FD |
| ISO1042 | 3.3 V | Integrated 5 kV galvanic isolation | Safety-isolated nodes |
| ADM3054 | 3.3 V | Isolated CAN + isolated DC/DC | Harsh environments |

**Isolation recommendation:** Because the golf cart 48 V battery system shares a chassis ground with the CAN bus, use an **isolated transceiver** (ISO1042 or ADM3054) or a 2-channel isolator (ISO7721) between the Kria 1.8 V logic and the TJA1050. This prevents ground loop currents from corrupting frames and protects the FPGA from ESD.

Reference (isolated CAN design): https://www.ti.com/lit/an/slla123/slla123.pdf

### Wiring Diagram

```
Kria KV260 (1.8 V MIO pins)
  CAN0_TX ──→ [Level Shifter 1.8V→3.3V] ──→ ISO1042 TXD
  CAN0_RX ←── [Level Shifter 3.3V→1.8V] ←── ISO1042 RXD
                                               │
                                    ┌──────────┴──────────┐
                                    │   ISO1042 (3.3V)     │
                                    │   Galvanic Isolation │
                                    └──────────┬──────────┘
                                               │
                                       120Ω ──┤ (if endpoint)
                                               │
                              CAN_H ──────────┤ ← Twisted pair trunk
                              CAN_L ──────────┘
                                               │
                                          [ECU node]
                                          [Other nodes...]
                                               │
                                       120Ω ──┘ (far endpoint)
```

---

## SocketCAN Linux Integration

### Overview

SocketCAN is the Linux kernel's CAN subsystem (since kernel 2.6.25). It exposes CAN controllers as standard network interfaces, allowing use of Berkeley socket API (`socket(AF_CAN, SOCK_RAW, CAN_RAW)`). This is the standard for embedded Linux on autonomous vehicles.

Kernel documentation: https://docs.kernel.org/networking/can.html

### Enabling the Interface (PetaLinux / Ubuntu on KV260)

```bash
# Bring up interface at 250 kbps
ip link set can0 type can bitrate 250000
ip link set can0 up

# Or for CAN-FD (500k arbitration, 2M data phase)
ip link set can0 type can bitrate 500000 dbitrate 2000000 fd on
ip link set can0 up
```

### can-utils Workflow

```bash
# Install
apt install can-utils   # or included in PetaLinux rootfs

# Monitor all frames
candump can0

# Log to file (MF4 / ASC)
candump -l can0          # writes candump-TIMESTAMP.log

# Send a frame
cansend can0 001#DEADBEEF00000000   # ID=0x001, 8 bytes

# Replay a log
canplayer -I candump-2026.log

# Bit rate / error stats
ip -details -statistics link show can0
```

### ROS2 Integration — ros2_socketcan

The Autoware Foundation's `ros2_socketcan` package (v1.4.0) bridges SocketCAN to ROS2 topics:

```
/from_can_bus  (ros2_socketcan_msgs/msg/Frame)  ← CAN RX
/to_can_bus    (ros2_socketcan_msgs/msg/Frame)  → CAN TX
```

Install:
```bash
apt install ros-humble-ros2-socketcan
# or build from source
cd ~/ros2_ws/src && git clone https://github.com/autowarefoundation/ros2_socketcan
colcon build --packages-select ros2_socketcan ros2_socketcan_msgs
```

Launch:
```bash
ros2 launch ros2_socketcan socket_can_bridge.launch.xml
  interface:=can0
```

Reference: https://github.com/autowarefoundation/ros2_socketcan  
ROS index: https://index.ros.org/p/ros2_socketcan/  
API reference: https://docs.ros.org/en/rolling/p/ros2_socketcan/

### Telemetry Logging Architecture

```
CAN bus
  │
  ▼
can0 (SocketCAN)
  │
  ├─→ candump -l  →  binary .log file  →  offline analysis (SavvyCAN / cantools)
  │
  └─→ ros2_socketcan →  /from_can_bus  →  ROS2 bag (rosbag2)
                                            → replay / playback for simulation
```

---

## Safety & CRC Validation

### CAN Frame-Level CRC (Built-in)

Standard CAN 2.0B includes a **15-bit CRC** (CAN-15) over the SOF through data fields. This is computed and verified entirely in hardware by the CAN controller — the AXI CAN IP and PS hard controller both handle it transparently. A CRC error triggers an error frame and automatic retransmission.

- CRC polynomial: `x^15 + x^14 + x^10 + x^8 + x^7 + x^4 + x^3 + 1`
- Error detection capability: all single/double-bit errors, all odd errors, burst errors up to 15 bits
- **No application code needed for CAN-layer CRC** — the hardware handles it.

Reference: https://imatrixsys.com/tutorials/pages/CAN-02-protocol-and-frames.html

### Application-Layer CRC / Checksum

For safety-critical commands (throttle, steering), add an **application-layer checksum** in the payload:

```
Frame payload (8 bytes):
  Byte 0: Command type  (0x01=throttle, 0x02=steer, 0xFF=estop)
  Byte 1: Value high    (signed int16, big-endian)
  Byte 2: Value low
  Byte 3: Sequence counter (0–255, wraps)
  Byte 4: Source ID     (0x01=estop, 0x02=aeb, 0x03=ai, 0x04=mission)
  Byte 5: Reserved
  Byte 6: Reserved
  Byte 7: CRC-8        (CRC-8/MAXIM over bytes 0–6)
```

CRC-8 is fast to compute in both Verilog and Python:
```python
# CRC-8/MAXIM (Dallas/iButton) polynomial 0x31
def crc8(data: bytes) -> int:
    crc = 0x00
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = ((crc << 1) ^ 0x31) & 0xFF if crc & 0x80 else (crc << 1) & 0xFF
    return crc
```

### Message Timeout Detection

The receiver (PS Linux side or PL arbiter) must detect **stale commands**. If a source stops transmitting, the last value must not persist indefinitely.

**Rule of thumb for golf cart speeds:**
- Max cart speed: ~25 km/h = 6.9 m/s
- Stopping distance (0.3 g decel): ~8 m
- Acceptable stale-command window before braking: **100 ms**
- Therefore: command frames must be sent at ≥ 10 Hz; timeout = 200 ms (2× period)

```python
# Python PS-side watchdog (pseudocode in ROS2 subscriber)
MAX_AGE_NS = 200_000_000  # 200 ms
def on_can_frame(frame):
    last_rx[frame.source_id] = time.time_ns()

def safety_tick():  # called at 50 Hz
    now = time.time_ns()
    for src in ALL_SOURCES:
        if now - last_rx[src] > MAX_AGE_NS:
            publish_safe_state()   # zero velocity, apply brakes
            log.warning(f"Source {src} timeout — safe state engaged")
```

### Heartbeat Frames

Assign a dedicated **heartbeat message** per node (separate from command frames):

| Node | Heartbeat ID | Period |
|---|---|---|
| E-Stop MCU | `0x700` | 50 ms |
| AEB module | `0x701` | 50 ms |
| GolfDrex AI | `0x702` | 50 ms |
| Mission Planner | `0x703` | 50 ms |

Heartbeat payload: `[node_id, state, error_flags, uptime_s_lo, uptime_s_hi, 0, 0, 0]`

If any node's heartbeat is absent for 3 consecutive periods, the safety supervisor transitions to E-Stop state and broadcasts `0x001#0000000000000000`.

### Error Handling Summary

| Fault | Detection | Response |
|---|---|---|
| CAN CRC error | Hardware (AXI CAN / PS CAN) | Automatic retransmit; log error counter |
| Application CRC mismatch | Software (PS ROS2 node) | Discard frame; increment fault counter |
| Command timeout | Software watchdog | Publish zero-velocity safe state |
| Heartbeat missing | Software supervisor | Trigger E-Stop via GPIO + CAN `0x001` |
| Arbitration loss excessive | Hardware error interrupt | Log; check bus load; alert |
| Bus-off state | Hardware (error counter >255) | Reset controller; alert operator |

---

## CAN FD vs CAN 2.0B for Golf Cart

### Comparison Table

| Parameter | CAN 2.0B | CAN FD |
|---|---|---|
| Max arbitration speed | 1 Mbps | 1 Mbps |
| Max data-phase speed | 1 Mbps | 5–8 Mbps |
| Max payload per frame | 8 bytes | 64 bytes |
| CRC | CRC-15 | CRC-17 / CRC-21 |
| Backward compatible | — | Partial (CAN-FD frames look like errors to CAN 2.0B nodes) |
| Typical golf cart ECU support | Yes (most controllers) | Unlikely on pre-2020 carts |
| Zynq UltraScale+ PS support | Yes (via xilinx_can) | Yes (CAN-FD hard controller) |
| AXI CAN PL IP | Yes (axi_can DS791) | Yes (axi_canfd PG223) |

### Recommendation

**Use CAN 2.0B at 500 kbps** for the initial build:
- Golf cart ECUs (Club Car IQ, E-Z-GO RXV) all support CAN 2.0B; none are confirmed CAN-FD.
- 500 kbps gives a ~16 µs frame time for a full 8-byte frame — plenty of headroom for 10 Hz command updates.
- If the ECU bus is 250 kbps (confirmed for Club Car IQ), match that rate.
- Upgrade to CAN-FD only if a future ECU or sensor (e.g., LIDAR controller) requires it.

Reference: https://influx-technology.com/can-vs-can-fd-the-differences-explained-simply/

---

## Key Findings & Recommendations

### Architecture Decision

```
┌─────────────────────────────────────────────────────────────────┐
│                     Kria KV260 SoC                               │
│                                                                   │
│  PS (ARM Cortex-A53)              PL (FPGA Fabric)               │
│  ┌─────────────────┐              ┌─────────────────────────┐    │
│  │ Ubuntu 22.04    │              │ axi_can IP (DS791)       │    │
│  │ SocketCAN       │  AXI4-Lite   │  + Priority Arbiter      │    │
│  │ ros2_socketcan  │◄────────────►│  (Verilog mux)           │    │
│  │ Safety watchdog │  Interrupt   │                          │    │
│  │                 │              │  Sources (AXI-Lite regs):│    │
│  │  Mission Plan.  │─────────────►│  [0] E-Stop  ID=0x001   │    │
│  │  GolfDrex AI    │─────────────►│  [1] AEB     ID=0x010   │    │
│  │  AEB            │─────────────►│  [2] AI      ID=0x100   │    │
│  │  E-Stop GPIO    │─────────────►│  [3] Mission ID=0x200   │    │
│  └─────────────────┘              └─────────┬───────────────┘    │
│                                             │ can_tx / can_rx    │
└─────────────────────────────────────────────┼───────────────────┘
                                              │
                                    [ISO1042 Isolated Transceiver]
                                              │
                                    120Ω ────┤
                                      CAN_H / CAN_L twisted pair
                                              │
                                         [Golf Cart ECU]
```

### Top Recommendations

1. **Sniff before you command.** Passively log 30 minutes of normal cart operation before writing any CAN frame. Build a DBC from observations.

2. **Use PS hard CAN-FD controllers for the initial prototype** (can0 on MIO pins + TJA1057G transceiver). This avoids a Vivado build cycle and lets you validate the protocol immediately via `candump`.

3. **Move the arbiter to PL for production.** Once protocols are validated, implement the AXI CAN + Verilog priority arbiter so E-Stop is enforced in hardware with sub-microsecond latency, independent of Linux scheduler jitter.

4. **Assign E-Stop ID = 0x001.** This guarantees CAN hardware arbitration always propagates the E-Stop frame even if other sources are transmitting simultaneously.

5. **Add application-layer CRC-8** in every command frame payload. The hardware CAN-15 catches physical errors; the app-layer CRC catches software bugs and malformed commands.

6. **Set 200 ms command timeout.** Any command source silent for 200 ms triggers safe state (zero velocity + brake). Tie this to a hardware watchdog on the E-Stop MCU as a last resort.

7. **Use isolated transceivers** (ISO1042 or ADM3054). The 48 V golf cart battery system creates ground potential differences that will corrupt signals and risk FPGA damage without isolation.

8. **CAN 2.0B at 500 kbps** (or 250 kbps if the ECU mandates it) is sufficient. CAN-FD is not needed unless a future sensor requires it.

---

## Sources

- CSS Electronics CAN bus sniffer / reverse engineering guide: https://www.csselectronics.com/pages/can-bus-sniffer-reverse-engineering
- Reverseengineer.net CAN automotive ECU workflow: https://reverseengineer.net/can-bus-reverse-engineering-automotive-ecu/
- Cartaholics Golf Cart Forum: https://cartaholics.com/forums/
- CAN_Commander (ESP32 CAN toolkit): https://github.com/MatthewKuKanich/CAN_Commander
- E-Z-GO & Club Car service PDFs: https://dalmanuals.com/collections/golf-cart-service-manuals
- Alltrax XCT48400IQ (Club Car IQ controller): https://alltraxinc.com/product/xct48400iq/
- AMD AXI CAN product page: https://www.amd.com/en/products/adaptive-socs-and-fpgas/intellectual-property/axi_can.html
- AMD/Xilinx AXI CAN datasheet DS791: https://docs.amd.com/v/u/en-US/ds791_axi_can
- Xilinx Wiki Linux CAN driver: https://xilinx-wiki.atlassian.net/wiki/spaces/A/pages/18842496/Linux+CAN+driver
- LogicTronix AXI CAN-FD IP PGL202: https://logictronix.com/wp-content/uploads/2025/01/LogicTronix_AXI_CAN_FD_IP_PGL202_Document-v2.0.pdf
- AMD KR260 CAN0/CAN1 forum thread: https://adaptivesupport.amd.com/s/question/0D54U00007ZGgVUSA1/kr260-add-can0-and-can1
- Kria KV260 2022.1 hardware architecture docs: https://xilinx.github.io/kria-apps-docs/kv260/2021.1/build/html/docs/build_petalinux.html
- NI — CAN identifiers and message priority: https://www.ni.com/docs/en-US/bundle/ni-xnet/page/can-identifiers-and-message-priority.html
- HMS Networks — CAN arbitration explained: https://www.hms-networks.com/tech-blog/blogpost/hms-blog/2024/06/18/what-is-can-arbitration-and-how-does-this-work
- TI SLLA123 — CAN arbitration electrical layer testing: https://www.ti.com/lit/an/slla123/slla123.pdf
- ISO1042 isolated CAN transceiver (TI): https://www.ti.com/product/ISO1042
- MCP2515 + TJA1050 module: https://github.com/yasir-shahzad/MCP2515-CAN-Bus-Module
- MCP2515 datasheet (Microchip): https://www.microchip.com/en-us/product/MCP2515
- MCP2515 + TJA1050 integration guide: https://www.partvane.com/blog/mcp2515-with-tja1050-can-guide/
- ros2_socketcan (Autoware Foundation): https://github.com/autowarefoundation/ros2_socketcan
- ros2_socketcan ROS index: https://index.ros.org/p/ros2_socketcan/
- SocketCAN Linux kernel docs: https://docs.kernel.org/networking/can.html
- CAN frame structure overview (HMS): https://www.hms-networks.com/tech-blog/blogpost/hms-blog/2024/06/18/can-message-format-an-overview
- CAN protocol & frame formats (imatrix): https://imatrixsys.com/tutorials/pages/CAN-02-protocol-and-frames.html
- CAN vs CAN-FD explained (Influx Technology): https://influx-technology.com/can-vs-can-fd-the-differences-explained-simply/
- CAN vs CAN-FD vs CAN XL (AESTECHNO): https://aestechno.com/can-fd-vs-can-xl-speeds-payloads-standards/

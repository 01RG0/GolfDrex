# FPGA & Hardware Failure Modes — Autonomous Golf Cart (Kria KV260)

**Project:** GolfDrex Autonomous Golf Cart  
**Platform:** AMD Kria KV260 (Zynq UltraScale+ MPSoC, XCK26)  
**Date:** 2026-12-24  
**Status:** Pre-build reference — read before wiring anything

> **Safety axiom:** Every failure mode that can produce motion must trigger the hardware e-stop. Software watchdogs are defense-in-depth, not primary safety.

---

## Table of Contents

1. [FPGA / PL Failures](#1-fpga--pl-failures)
2. [Hardware & Sensor Failures](#2-hardware--sensor-failures)
3. [Power Failures](#3-power-failures)
4. [Summary Risk Table](#4-summary-risk-table)
5. [Boot Sequence Checklist](#5-boot-sequence-checklist)

---

## 1. FPGA / PL Failures

### 1.1 Vivado Synthesis Fails — Timing Violations

**What happens:** Vivado reports negative slack (WNS < 0) on the PL design. This almost always surfaces on paths between the PS-PL AXI interconnect and custom IP, or inside FINN-generated inference cores, or across asynchronous clock domains when CDC logic is insufficient. The bitstream can still be generated with timing failures if `SEVERITY` is set to WARNING — a silent killer.

**Detection:**
- During build: check `impl_1/runme.log` for `WNS=` values; fail the build script if WNS < 0 or TNS < −1 ns.
- At runtime: inject a known test vector into the PL inference core at startup and compare the output to a golden value. A timing-failed core will return garbage intermittently, not consistently.
- Use Vivado's post-route timing report: `report_timing_summary -file timing_summary.rpt` and grep for `VIOLATED`.

**Immediate mitigation:**
- Never load a bitstream built with timing violations onto a moving cart — tie the build system to a CI check that blocks if WNS < 0.
- If discovered at runtime (via golden-vector check failure), halt the cart and fall back to the backup autonomy mode (see §1.3).

**Backup plan:**
- Keep a known-good bitstream on a second partition of the SD card or in `/boot/backup.bit`. The boot script loads the backup when the golden-vector self-test fails three times.
- Run the obstacle-avoidance fallback entirely on the PS ARM cores (slower but safe — 2 m/s max speed, reduced scan rate).

**Prevention:**
- Constrain clocks explicitly in XDC: never rely on Vivado's inferred clocks for PS-PL interfaces.
- For FINN IP, run at 50 MHz during bring-up; prove timing first, then clock up to 100 MHz in 10 MHz increments.
- Apply register retiming (`set_property STEPS.SYNTH_DESIGN.ARGS.RETIMING true [get_runs synth_1]`).
- Set the AXI data-mover clock to match the PL clock, not the PS full-speed clock, to reduce cross-domain paths.

---

### 1.2 Bitstream Corruption on SD Card or eMMC

**What happens:** The `.bit` or `.xclbin` file on the boot medium gets corrupted. Causes: SD card wear-out (MLC/TLC cards have ~3,000–10,000 write cycles), filesystem corruption after an unclean shutdown (e.g., power cut during write), or SD card contact oxidation on an outdoor vehicle. The KV260 will either hang at the FSBL stage, produce a partial configuration, or fail to load the DFX region.

**Detection:**
- Store a SHA-256 hash of each production bitstream in a companion `.sha256` file. Verify before every load:
  ```bash
  sha256sum -c /boot/bitstream.bit.sha256 || halt_and_alarm
  ```
- The KV260's FSBL logs configuration status to UART0 (115200 8N1). Capture this in the initramfs and persist to a ring-log in RAM. If the PL `DONE` pin never asserts within 5 s, the FSBL raises a fault.
- Monitor `/sys/class/fpga_manager/fpga0/state` — if it stays `operating_failed`, the bitstream load failed.

**Immediate mitigation:**
- Unmount SD card partitions as read-only except during explicit updates. Use `noatime,ro` mount flags for `/boot`.
- On load failure, attempt the backup bitstream automatically before alarming the operator.

**Backup plan:**
- Two-slot SD scheme: slot A = production, slot B = last-known-good. The boot script tries slot A first; if SHA-256 or DONE assertion fails, it tries slot B, then halts with the e-stop active if both fail.
- Alternatively: store a minimal "safe park" bitstream in QSPI flash (the KV260 has 256 Mb QSPI). The safe-park bitstream only controls the brake relay — no motion possible.

**Prevention:**
- Use industrial-grade SD (SLC NAND, e.g., Swissbit S-45u) or the KV260's eMMC option for production.
- Implement journaled filesystem (ext4 with `journal_data=ordered`, or f2fs) on the boot partition.
- After every bitstream update, write the hash file and sync before unmounting.
- Keep the SD card write-protected (physical tab) except during maintenance.

---

### 1.3 PL Doesn't Program — Boot Sequence / .xclbin Load Error

**What happens:** The XRT (Xilinx Runtime) `xclbin` load call returns an error code, or the FPGA manager reports a failure. Root causes: kernel driver not loaded, incompatible shell version (the KV260 uses a DFX shell — the `.xclbin` must match the installed shell UUID), permissions issue, or the PL is stuck in reset because the PS power rails didn't sequence correctly.

**Detection:**
- In software: check the return value of `xrt::device::load_xclbin()` or `xclLoadXclBin()`. Log the error string — XRT error codes distinguish "file not found", "incompatible shell", and "hardware error".
- Check `/proc/device-tree/chosen/xlnx,eemi-firmware` for PMU firmware status.
- Run `xbutil examine` at startup — it reports the shell UUID, PL state, and thermal readings.

**Immediate mitigation:**
- If `.xclbin` fails to load, the cart must not move. Gate the motor enable signal on PL_DONE in hardware (a simple AND gate with a latch): the motor controller only gets an ENABLE signal after PL reports healthy.
- Retry the load once after a full PL reset (`/sys/class/fpga_manager/fpga0/flags` = 0, then re-attempt).

**Backup plan:**
- If the PL remains unprogrammed after two attempts, the PS can still run a CPU-only obstacle avoidance path using the ARM Cortex-A53 cores and direct USB-connected LiDAR. No FPGA inference — use a lightweight decision tree in software instead.
- Alert operator via buzzer (driven from PS GPIO, not PL) and limit speed to 0.5 m/s.

**Prevention:**
- Match `.xclbin` to the platform exactly — store the target shell UUID in a build manifest and check it in CI.
- Keep the DFX shell firmware updated via Xilinx's `dfx-mgr` service; pin the version in your Yocto/PetaLinux recipe.
- Do not update the shell and the `.xclbin` independently — always update as a matched pair.

---

### 1.4 AXI Bus Lockup — PS-PL Communication Hangs

**What happens:** An AXI master issues a transaction that never receives a response — typically because a slave IP crashed, an AXI interconnect is stuck in a deadlock, or a DMA engine issued an out-of-range address that traps the interconnect. The PS CPU hangs waiting for an AXI response, and the entire system freezes. This is one of the nastiest Zynq failure modes because it can freeze the safety watchdog itself.

**Root causes on KV260:**
- DMA to/from FPGA with a stale descriptor pointing to unmapped memory.
- Slave IP missing a timeout or error-response handler (the AXI spec requires OKAY/SLVERR/DECERR — an IP that never responds violates the spec).
- Clock gating the PL while an AXI transaction is in flight.
- FINN IP not asserting `m_axis_result_tvalid` within the expected cycle count (PS-side DMA waits forever).

**Detection:**
- Hardware: implement an AXI bus watchdog in the PL — a counter that fires an interrupt to the PS if no AXI transaction completes within N cycles (N = max expected latency × 2). Xilinx provides `axi_timebase_wdt` and `axi_slave_error_handler` IPs.
- Software: the Linux kernel's `zynqmp_fpga` driver logs AXI errors to `dmesg`. Monitor for `DECERR` or `SLVERR` messages.
- Implement a PS-side software watchdog in a high-priority RT thread: if the main control loop doesn't complete within 50 ms, declare a lockup and trigger PL reset.

**Immediate mitigation:**
- The AXI watchdog fires an interrupt that the PS handles by: (1) issuing a PL reset via `PCAP`, (2) clearing the DMA descriptor ring, (3) re-loading the bitstream. Total recovery time: ~2 s.
- During recovery, the PS drives a "fail-safe" speed command of 0 m/s to the motor controller via a CAN message that runs independent of PL state.

**Backup plan:**
- If two consecutive AXI lockup recoveries occur within 60 s, declare the PL unhealthy and lock the cart to CPU-only mode (§1.3 backup).
- Hardware fallback: a dedicated STM32 or similar MCU monitors a heartbeat from the PS. If the heartbeat stops for >100 ms, the MCU pulls the e-stop relay open — this survives a full PS AXI freeze.

**Prevention:**
- Always include AXI slave timeout logic in every PL IP (Xilinx's AXI Infrastructure IP provides this).
- Validate all DMA descriptors before submitting: check address ranges against the memory map at software init.
- Never gate the PL clock while an AXI master has an outstanding transaction. Use the AXI clock gating handshake protocol.
- Fuzz-test the AXI interface during HIL testing: inject random addresses and verify SLVERR is returned, not a hang.

---

### 1.5 Clock Domain Crossing Failures

**What happens:** Signals cross between two asynchronous clock domains without proper synchronization (double-register, handshake, or FIFO). Results: metastability-induced bit flips in control registers, corrupted sensor data, or spurious edge detection. These failures are intermittent and temperature/frequency-dependent, making them extremely hard to debug in the field.

**Common sources on KV260:**
- LiDAR data at 100 MHz PL processing clock vs. 200 MHz PS AXI clock.
- GPS 1PPS signal (asynchronous external) feeding a PL counter clocked at 100 MHz.
- IMU SPI done signal crossing from SPI clock domain to processing clock domain.
- CAN receive interrupt crossing from PS clock to PL logic.

**Detection:**
- Vivado CDC analysis: run `report_cdc -file cdc_report.rpt` and treat all CDC violations as errors, not warnings.
- At runtime: inject a known test pattern across each CDC interface at startup. A metastable path will produce occasional one-bit errors in the test pattern.
- Use Xilinx's built-in MTBF analysis in Vivado to flag synchronizer chains with MTBF < 1,000 years.

**Immediate mitigation:**
- None at runtime — once CDC metastability manifests as a system error, treat it the same as a PL reset scenario (§1.4).

**Backup plan:**
- Same as §1.3 — degrade to PS-only operation if PL reliability is in question.

**Prevention:**
- Use only proper CDC primitives: `xpm_cdc_single`, `xpm_cdc_handshake`, `xpm_cdc_gray` (for counters), `xpm_cdc_fifo` (for data streams). Never use two FFs manually — they won't be recognized by CDC analysis.
- Mark every CDC path in XDC with `set_false_path -from [get_clocks clk_a] -to [get_clocks clk_b]` only after verifying proper synchronization is in place.
- Run CDC sign-off in CI before merging any RTL change.

---

### 1.6 FPGA Fabric Overheating / Thermal Shutdown

**What happens:** The KV260's XCK26 has a junction temperature limit of 100°C (commercial) / 125°C (industrial). On an outdoor cart in summer sun with a loaded PL (FINN inference running continuously), the chip can exceed this. The PMU will throttle the PS clocks at ~95°C and issue a XSEM fault. Above 110°C, the chip may latch up. The aluminum heatsink on the KV260 SOM is sized for lab use; outdoor solar loading + convective heating from the motor controller can easily add 20°C.

**Detection:**
- Read temperature continuously from the SYSMON: `/sys/bus/iio/devices/iio:device0/in_temp0_ps_temp_raw` × 509.3140625 / 65536 − 280.23 (apply Xilinx calibration formula).
- Set a software alarm at 85°C (10°C below throttle point) and a hard shutdown at 95°C.
- Log temperature to the ring buffer every 1 s for thermal trend analysis.

**Immediate mitigation:**
- At 85°C: reduce PL inference duty cycle (skip every other LiDAR scan for inference, use the last result).
- At 90°C: halt forward motion, engage brake, run fan at max, alert operator.
- At 95°C: trigger e-stop and halt all PL clocks (PMU will do this anyway).

**Backup plan:**
- If the KV260 enters thermal throttling and the cart is moving, the heartbeat-MCU watchdog detects the PS slowdown and applies the brake independently.

**Prevention:**
- Add a heatsink with known thermal resistance to the SOM module — the stock heatsink is ~15°C/W; target ≤ 8°C/W with a fan-assisted sink.
- Mount the KV260 in shade; use a reflective enclosure for the electronics box.
- Derate PL utilization: keep LUT usage below 70% and DSP usage below 80% to reduce static + dynamic power.
- For FINN inference: quantize to INT4 weights where accuracy allows — lower precision = fewer LUT chains = less heat.

---

### 1.7 BRAM Read/Write Errors — Single Event Upsets (SEU)

**What happens:** Cosmic ray neutrons or alpha particles from packaging materials can flip individual bits in FPGA SRAM cells. For the KV260 running outdoors at ground level, the SEU rate for BRAM is roughly 1–10 FIT (failures per billion hours) per megabit — meaning with 912 Kb of BRAM used for FINN weights, expect ~0.01–0.1 upsets per 1,000 hours of operation. A single flipped weight bit in a critical neural net layer can cause a misclassification (e.g., "obstacle" → "clear path").

**Detection:**
- Enable Xilinx Soft Error Mitigation (SEM) IP: `xem_controller`. This continuously scrubs BRAM and configuration memory, counting and correcting single-bit errors and flagging double-bit (uncorrectable) errors.
- Expose the SEM error count via AXI-lite to the PS. Increment a software counter on each correction. If the correction rate exceeds 10 events/hour, the BRAM is in a high-radiation environment — alert and log.
- Periodically (every 10 s) re-verify critical BRAM contents (e.g., the first layer of the FINN net) against a CRC stored in PS DRAM.

**Immediate mitigation:**
- Single-bit errors: SEM corrects them transparently. Log the event but continue.
- Double-bit errors (uncorrectable): halt inference, reload bitstream (which refreshes all BRAM), resume.
- If correction rate is high (interference, altitude, strong radiation source): reduce inference reliance, increase safety margins.

**Backup plan:**
- For the neural net weights specifically: store a copy in PS DDR. On double-bit SEU, reload weights from DDR into BRAM via DMA, verify CRC, resume.

**Prevention:**
- Enable SEM IP in every production build — it costs ~1,000 LUTs and 2 BRAMs and is worth it.
- Keep BRAM utilization below 80% to leave headroom for SEM scrub overhead.
- ECC is available on some UltraScale+ BRAM primitives — use `WRITE_MODE_A/B = READ_FIRST` with ECC enabled where the tool supports it.

---

### 1.8 FINN-Generated IP Doesn't Meet Timing at 100 MHz

**What happens:** FINN's HLS-generated Vivado IP has complex, deeply-pipelined dataflow architectures. The timing of FINN-generated IPs is highly sensitive to quantization (INT8 vs. INT4), network topology (wide layers generate massive LUT trees), and the target part. The XCK26 has a moderate logic density — a large network at INT8 may not close timing at 100 MHz without manual pipelining insertions.

**Detection:**
- Build CI: fail on WNS < 0, specifically for the FINN IP hierarchy. Use `get_timing_paths -through [get_cells -hierarchical -filter {NAME =~ *finn*}]` to isolate FINN paths.
- Monitor WNS trend across FINN model updates — a model that added 2 more layers may push timing negative.

**Immediate mitigation:**
- Reduce FINN clock frequency: 75 MHz or even 50 MHz. The inference latency increases proportionally, but for a golf cart at ≤5 m/s with LiDAR updated at 10 Hz, 50 MHz is entirely adequate.
- Apply `set_multicycle_path -setup 2` on the FINN output pipeline if two-cycle latency is acceptable.

**Backup plan:**
- Keep a 50 MHz "safe" build alongside the 100 MHz build. The boot script can select the safe build after a timing self-test fails.

**Prevention:**
- Use FINN's built-in timing estimation before synthesis: set `target_fps` conservatively and let FINN fold layers to meet it.
- Quantize aggressively (INT4/UINT4) for inference layers — this halves the DSP/LUT usage and dramatically improves timing.
- Apply `-directive AggressiveExploreWithRemap` in Vivado implementation for FINN designs.
- Pipeline the FINN→AXI-Stream interface register stage: add one register slice between FINN output and the AXI interconnect.

---

### 1.9 PL Reset Doesn't Deassert Properly

**What happens:** The PL reset signal (`pl_resetn0` from PMU) fails to deassert after a soft reset. This leaves the entire PL fabric — all custom IP, AXI slaves, DMA engines — in perpetual reset. The PS will appear healthy (Linux boots fine) but every AXI access to the PL returns DECERR or times out. This is subtle because the PS boots normally and all software starts, but all PL interactions fail silently if the driver doesn't check for it.

**Root causes:**
- PMU firmware bug (seen in some PetaLinux versions before 2022.2).
- Power supply glitch during reset sequence that doesn't meet PMU reset hold time.
- Explicit software reset via PCAP that sets PL_PROG_B but never releases it.

**Detection:**
- Read `PL_RESETN0` status from PMU firmware via IPI (inter-processor interrupt) message.
- The `/sys/class/fpga_manager/fpga0/state` will show `operating` only if reset has fully deasserted and the bitstream programmed. Any other state means PL is not operational.
- Check `dmesg | grep -i "pl reset"` — the zynqmp PL driver logs reset deassert events.

**Immediate mitigation:**
- Issue a PMU reset request via the PMU mailbox: write to `IPI_CH0_TRIG` with the PLM_RESET IPI message. Wait 100 ms, check state again.
- If still stuck: power-cycle the KV260 (the PMU reset path goes through the system PMIC; a full power cycle always works).
- The hardware watchdog (external MCU) handles the power-cycle fallback if the PS itself is frozen.

**Backup plan:**
- CPU-only mode (§1.3 backup) until PL reset issue is resolved.

**Prevention:**
- Upgrade to PetaLinux 2023.1 or later which includes PMU firmware fixes for reset sequencing.
- In boot scripts, always verify `fpga0/state == operating` before marking the system ready.
- Add a 500 ms delay between PMU reset deassert and the first AXI access — this covers slow PLL lock times.

---

## 2. Hardware & Sensor Failures

### 2.1 CAN Bus — Single Transceiver Failure

**What happens:** The CAN transceiver IC (e.g., TCAN1051, MCP2562) fails open or shorted. If CANH or CANL is shorted to GND or VBAT, the entire bus is taken down — all nodes lose communication, including the motor controller. This is a single point of failure if there's only one CAN bus segment.

**Detection:**
- CAN bus health: in software, track `can0` socket error frames. The Linux `ip link show can0` output shows `RX-ERR` and `TX-ERR` counts. If error count climbs to 127 (error passive) or 255 (bus-off), the node is impaired.
- Transceiver failure: if `TX-ERR` is 0 but `RX-ERR` climbs, the local transceiver's dominant-bit injection is working but reception is broken (receiver failure). If both climb simultaneously on all nodes, it's a bus short.
- Use a CAN bus analyzer (Peak PCAN-USB or similar) during commissioning to record baseline error rates.

**Immediate mitigation:**
- On CAN bus-off: attempt one automatic recovery (`ip link set can0 type can restart-ms 100`). If the bus re-establishes within 500 ms, continue with a watchdog on the error counter.
- If CAN does not recover within 1 s: the motor controller receives no speed commands → its own internal timeout fires and it applies regenerative braking and stops. Verify this behavior during commissioning by deliberately pulling the CAN connector.

**Backup plan:**
- For the motor controller specifically: configure it to default to 0% throttle and apply the brake after 200 ms with no valid CAN heartbeat. This is the most important safety behavior to validate.
- If two CAN segments are used (redundant): route speed commands over both; the motor controller accepts either.

**Prevention:**
- Use industrial-grade transceivers rated for automotive (AEC-Q100 Grade 1) — not consumer-grade parts.
- Add TVS protection on CANH/CANL (e.g., PESD2CAN) to handle ESD from the motor system.
- Terminate the bus correctly: 120 Ω at each physical end. Missing termination causes reflections that increase error rates → premature bus-off.
- Route CAN wiring away from motor power cables — induced noise is a primary cause of CAN bit errors on motor-driven vehicles.

---

### 2.2 CAN Bus — Missing Termination / Ground Loop

**What happens:** CAN termination resistors are missing or of wrong value. The differential impedance mismatch causes signal reflections, manifesting as intermittent CRC errors, especially at higher speeds (>500 kbps). Ground loops between CAN nodes powered from different DC rails cause common-mode voltage shifts that exceed the transceiver's input range.

**Detection:**
- Measure CANH−CANL differential at idle: should be 0 V (recessive = 0 V differential). Any DC offset > 500 mV indicates a ground loop.
- Measure bus impedance with all nodes powered off: should read ~60 Ω between CANH and CANL (two 120 Ω terminators in parallel).
- Monitor CAN error counters: rising CRC error rate is the primary runtime indicator.

**Immediate mitigation:**
- Ground loops: add an isolated CAN transceiver (e.g., ISOW1044) on any node powered from a separate supply. This breaks the ground loop.
- Missing termination: add stub termination at the motor controller and at the KV260 CAN adapter. The correct location is the two physical end-nodes, not random taps.

**Backup plan:**
- Same as §2.1 — motor controller defaults to 0% throttle on CAN bus-off.

**Prevention:**
- During wiring: use a T-topology only for short stubs (< 1 m). For longer runs, daisy-chain.
- Document which nodes are bus-terminating and check at every maintenance visit.
- Use CAN FD-capable hardware even if running classic CAN — the better transceiver quality reduces sensitivity to marginal termination.

---

### 2.3 LiDAR — Motor Failure

**What happens:** The rotating mechanism in a spinning LiDAR (e.g., RPLidar A3, RPLIDAR C1, Velodyne) requires a brushless DC motor. Motor failure stops rotation — the sensor provides scan data only from a fixed angle, or no data at all, with no error flag in the data stream. The driver may not detect the stall.

**Detection:**
- Monitor the scan rate: a healthy RPLidar A3 reports at 15 Hz ± 1 Hz. If `scan_rate < 5 Hz`, declare motor fault.
- Check the `motor_speed` field in the RPLIDAR SDK's `ScanResult`. Values near 0 RPM indicate stall.
- Implement a scan completeness check: if fewer than 300 points per 360° scan are received, the sensor is degraded.
- Hardware: a tachometer output (many LiDARs provide this) fed to a PS GPIO enables a hardware-level RPM check.

**Immediate mitigation:**
- Halt forward motion, apply brake, alert operator.
- If the LiDAR has a motor restart command (RPLidar SDK: `startMotor()`), issue it. Wait 3 s for spin-up. If scan rate doesn't recover, declare permanent fault.

**Backup plan:**
- Use the ultrasonic sensor array for close-range obstacle detection (≤ 3 m) while moving at reduced speed (≤ 0.5 m/s) until maintenance.
- GPS + IMU dead-reckoning to reach the nearest safe parking location.

**Prevention:**
- Mount LiDAR away from water spray (the motor and bearing are not waterproof on most units).
- Clean the motor vent holes periodically — grass clippings are a primary source of motor debris on a golf course.
- Keep a spare LiDAR unit on-site for field swap.

---

### 2.4 LiDAR — USB Disconnect / Serial Buffer Overflow

**What happens:** The LiDAR connects via USB-serial. On a vibrating vehicle, USB connectors can lose contact intermittently. Additionally, if the host CPU is overloaded and doesn't drain the USB serial buffer fast enough, the buffer overflows and the driver throws a `BUFFER_OVERFLOW` error — causing the ROS2 `rplidar_ros` node to drop frames silently or crash.

**Detection:**
- Monitor `/dev/ttyUSB0` existence: `udevadm monitor` or inotify on `/dev`. Log every disconnect event.
- In the LiDAR ROS2 node: track the timestamp of the last received scan. If `now - last_scan_time > 500 ms`, declare the sensor disconnected.
- Monitor `dmesg` for USB error messages: `xhci_hcd: ERROR Transfer event TRB DMA`.
- Track received point count per scan — a sudden drop to 0 precedes driver crash.

**Immediate mitigation:**
- On USB disconnect: immediately halt if `time_since_last_scan > 500 ms` and no other range sensor can substitute. Apply brake.
- Attempt automatic USB reset via `usbreset` utility or by writing to the USB device's power sysfs node. Allow one automatic recovery attempt.

**Backup plan:**
- Ultrasonic + IMU dead-reckoning for emergency park (see §2.3 backup).
- If using an Ethernet-connected LiDAR (Velodyne VLP-16, Ouster OS0), USB disconnect is not an issue — Ethernet with locking connectors is more reliable for outdoor use.

**Prevention:**
- Use USB retention clips or LOCTITE on the USB connector.
- Use a USB hub with a metal housing and screw-lock connectors.
- Set real-time priority (`SCHED_FIFO`, priority 90) for the LiDAR driver thread to prevent buffer overflow under load.
- Consider an Ethernet-connected LiDAR for a production vehicle.

---

### 2.5 IMU — I2C/SPI Hang

**What happens:** The I2C bus hangs — typically because the IMU (e.g., BNO085, ICM-42688-P) NAKed a transaction mid-byte (e.g., after a power glitch) and the master's I2C clock stopped, leaving SCL held low by a slave that is waiting for more clocks to complete its byte. Linux's I2C driver may not recover from this state, leaving subsequent transactions returning `EIO`.

**Detection:**
- Wrap every I2C read with a timeout. If `i2cget` returns `EIO` or takes > 10 ms, declare a bus error.
- Monitor the IMU data publication rate in ROS2. If `imu/data` topic rate drops below 50 Hz (from nominal 200 Hz), the driver is stalled.
- Check kernel `dmesg` for `i2c i2c-1: timeout`.

**Immediate mitigation:**
- I2C bus recovery sequence (per I2C specification): toggle SCL 9 times with SDA high, then issue a STOP condition. Linux kernel >= 4.8 supports `I2C_FUNC_SMBUS_QUICK` bus recovery, but it may need to be triggered manually via `echo "1" > /sys/bus/i2c/devices/i2c-1/delete_device` followed by re-registration.
- If software recovery fails: toggle the IMU's VCC supply via a PS GPIO-controlled load switch (e.g., TPS22810). A 100 ms power cycle resets the I2C state machine.
- Until IMU recovers: use GPS velocity and wheel encoder dead-reckoning for attitude, reduced to 2D.

**Backup plan:**
- If IMU is completely unavailable, limit to straight-line travel on flat terrain at ≤ 1 m/s. Disable any maneuver requiring accurate attitude (hill climbing, tight turns).

**Prevention:**
- Use SPI instead of I2C for the IMU — SPI does not have the clock-stretching hang problem. Most high-end IMUs (ICM-42688, ADIS16505) support SPI.
- Add a hardware I2C bus recovery IC (e.g., TCA9545A I2C switch with reset) that can be reset by a PS GPIO.
- Pull-up resistors: use 2.2 kΩ for 400 kHz I2C, not 10 kΩ — higher pull-up current makes the bus more robust to glitches.

---

### 2.6 IMU — Vibration Saturation / Gyro Drift Exceeds Bound

**What happens:** Golf cart motors and terrain vibration can saturate the IMU's accelerometer and gyroscope. At 2,000 dps full-scale, a gyro hit by a 3,000 dps impulse (from a pothole) will clip and produce incorrect integration. Even without saturation, vibration-induced noise (200–500 Hz from motor PWM harmonics) aliases into the IMU bandwidth and causes sensor drift.

**Detection:**
- Check raw gyro magnitude: if `|ω_x| + |ω_y| + |ω_z| > 1800 dps`, saturation risk. Log and flag.
- Track attitude uncertainty covariance in the EKF. If the position/heading uncertainty grows faster than 0.1°/s, the IMU is degraded.
- Monitor accelerometer magnitude: `|a| should be ≈ 9.81 m/s² at rest ± 0.5 m/s²`. Large deviations during motion indicate vibration or saturation.

**Immediate mitigation:**
- Reduce vehicle speed on rough terrain (detected by high accelerometer variance).
- Reset EKF to GPS-only localization when IMU covariance exceeds threshold.

**Backup plan:**
- GPS heading from two sequential positions (requires > 0.3 m travel for reliable heading). Less accurate but adequate for low-speed operation.

**Prevention:**
- Mount the IMU on a 2 mm silicone damper plate — attenuates 500 Hz motor vibration by ~20 dB.
- Use an IMU with a built-in vibration-robust filter (BNO085's IME filter, or a tactile sensor fusion approach).
- For motor PWM frequency: set above the IMU bandwidth (most IMUs have a 400 Hz–1 kHz anti-alias filter). A 20 kHz PWM carrier stays well above this.
- Select an IMU with higher full-scale range (e.g., ADIS16500 at ±450°/s but very low noise floor).

---

### 2.7 GPS — Satellite Signal Loss (Trees / Buildings)

**What happens:** Golf courses have trees, cart barns, and clubhouses that block GPS signals. Under a tree canopy, the number of tracked satellites can drop from 10+ to 3 or fewer, causing the position solution to degrade or fail. HDOP (horizontal dilution of precision) rises sharply, making the position fix unreliable.

**Detection:**
- Monitor HDOP from the NMEA `$GPGSA` sentence: HDOP > 2.5 = poor, > 5 = very poor, no fix = fatal.
- Track satellite count from `$GPGSV`. If `num_sats < 4`, the fix is 2D-only or unavailable.
- Compare GPS position with EKF-predicted position from dead-reckoning. If divergence > 2 m with HDOP < 2, the GPS is outputting stale or erroneous data (e.g., last known position).
- Monitor `fix_quality` from `$GPGGA`: 0 = no fix, 1 = GPS, 4 = RTK fixed, 5 = RTK float.

**Immediate mitigation:**
- When HDOP > 2.5: switch to GPS-aided dead-reckoning (wheel odometry + IMU). Allow up to 30 s of dead-reckoning at ≤ 2 m/s.
- When no GPS fix for > 30 s: halt and wait for fix, or return to last known clear-sky waypoint.

**Backup plan:**
- Pre-mapped waypoints with known GPS drop-out zones. At each zone entry, record the entry position and dead-reckon through. Exit the zone with accumulated error bounded by map constraints (lane width).
- Use dual-antenna GPS for heading (e.g., u-blox ZED-F9P with two antennas) — provides heading even during position outages.

**Prevention:**
- Use a multi-constellation receiver (GPS + GLONASS + Galileo + BeiDou) — 4 constellations can give 30+ SVs, maintaining 4-SV coverage under moderate canopy.
- Survey the golf course to identify dead zones and annotate the route map.
- Mount the GPS antenna in the highest, most unobstructed position on the cart.

---

### 2.8 GPS — NTRIP Stream Drop for RTK

**What happens:** RTK (Real-Time Kinematic) GPS requires a continuous NTRIP correction stream from a base station or CORS network over cellular or WiFi. If the connection drops (cellular dead zone, WiFi range limit, server timeout), the RTK receiver degrades from RTK Fixed (2 cm accuracy) to RTK Float (20 cm) to Standalone (1–3 m). For lane-keeping on a 3 m wide cart path, RTK Float is marginal and Standalone is unacceptable.

**Detection:**
- Monitor NTRIP connection state in the NTRIP client software (STRSVR, RTKLIB). Log every disconnection event with timestamp.
- Track `fix_quality` from `$GPGGA`: 4 = RTK Fixed, 5 = RTK Float. Alert when it drops from 4 to 5, halt when it drops to 1.
- Measure correction age (`$GPGGA` age-of-differential-data field): if > 30 s, corrections are stale and accuracy degrades.

**Immediate mitigation:**
- On RTK Float: reduce speed to ≤ 1.5 m/s and increase lane-keeping safety margins.
- Attempt NTRIP reconnect every 5 s. If reconnection fails for > 60 s, halt at next safe stop.
- During brief outages (< 10 s): carry forward last known RTK position with dead-reckoning.

**Backup plan:**
- Local base station (a second u-blox ZED-F9P mounted at a known fixed point) operating over LoRa radio (e.g., SiK telemetry). A LoRa link at 915 MHz with directional antenna covers a typical golf course without cellular dependency.
- SBAS (WAAS/EGNOS) corrections as a fallback — provides ~1 m accuracy, adequate for parking but not for lane-keeping.

**Prevention:**
- Use dual cellular modem (2× SIM from different carriers) with automatic failover.
- Position the WiFi access points with overlapping coverage across the entire course.
- Keep the NTRIP client configured to auto-reconnect with exponential backoff (not fixed retry).

---

### 2.9 Wheel Encoders — Optical Disk Contamination

**What happens:** Optical quadrature encoders (or hall-effect sensors) on the rear wheels accumulate mud, grass clippings, and water. Optical disk contamination causes the IR beam to be blocked → encoder reads zero velocity even when the wheel is spinning. This causes the EKF to believe the cart has stopped while it's still moving, leading to divergent odometry.

**Detection:**
- Cross-reference wheel encoder velocity with IMU-integrated velocity. If the two diverge by > 0.3 m/s for > 500 ms, declare encoder fault on the affected wheel.
- Monitor encoder signal quality (if available from the encoder): some encoders provide an AGC or signal strength output.
- Compare left vs. right encoder: if one reads zero while the other reads > 0 during forward motion, the zero-reading encoder is likely contaminated.

**Immediate mitigation:**
- Mark the contaminated encoder as failed. Fall back to single-encoder + GPS + IMU for odometry until cleaned.
- Reduce speed to ≤ 1 m/s when operating on a single encoder.

**Backup plan:**
- GPS-based velocity estimation (from two sequential positions) as a primary velocity source when both encoders are compromised. Only safe at > 0.3 m/s (minimum GPS velocity resolution).

**Prevention:**
- Use sealed, IP67-rated encoders (e.g., Kübler F3663, Dynapar HS35R) or magnetic encoders (e.g., AMS AS5147P) — magnetic encoders are immune to optical contamination.
- Mount encoders inside the wheel hub rather than externally.
- Add mud guards over the encoder disks.

---

### 2.10 Wheel Encoders — Connector Vibration Failure

**What happens:** Encoder cables use small-pitch connectors (JST-PH, Molex Micro-Fit) that are not designed for high-vibration environments. The connector can loosen or develop intermittent contact, causing brief encoder dropout and spurious velocity spikes in the odometry.

**Detection:**
- Watch for sudden encoder velocity spikes (> 5× steady-state speed for < 10 ms) — these are connection glitch artifacts, not real motion.
- Monitor encoder signal continuity: a 100 Ω series resistor + voltage divider in a companion-pin circuit can detect open-circuit conditions.

**Immediate mitigation:**
- Filter encoder velocity with a rate-of-change limiter: reject updates where `|dv/dt| > 20 m/s²` (physical acceleration limit for a golf cart).
- If intermittent contact causes > 10 velocity spikes per second, declare encoder unhealthy.

**Backup plan:**
- Same as §2.9 backup.

**Prevention:**
- Use MIL-DTL-38999 or Deutsch DT-series connectors for all wheel-area wiring — these are vibration-rated and lock positively.
- Apply strain relief with cable clamps within 50 mm of the connector.
- Use automotive-grade twisted-pair cable for quadrature encoder lines to reject induced noise.

---

### 2.11 Ultrasonic Sensors — False Echoes from Wet Surfaces

**What happens:** Rain or dew on the ground creates a smooth, reflective surface that produces specular reflections. The ultrasonic pulse reflects off the wet ground at a shallow angle and returns to the wrong sensor (crosstalk), or to the same sensor at an unexpected time (multipath), causing false short-range detections (phantom obstacles). Water on the sensor face also attenuates or scatters the beam.

**Detection:**
- Compare ultrasonic readings against LiDAR ground-truth. If ultrasonic reports an obstacle at distance D but LiDAR shows clear at the same bearing, the ultrasonic is producing a false positive.
- Monitor environmental conditions: if rain is detected (e.g., from a simple rain sensor or accelerometer-based rain detection), apply the wet-surface filter.
- Statistical filter: reject readings that persist for < 2 consecutive scans — real obstacles persist; multipath reflections are transient.

**Immediate mitigation:**
- In wet conditions: increase the ultrasonic detection threshold (minimum echo amplitude) to reject weak multipath echoes. Reduce reliance on ultrasonic for path planning; use LiDAR as primary.
- Apply a 3-of-5 median filter on ultrasonic readings — transient false echoes are filtered out.

**Backup plan:**
- Disable ultrasonic sensors entirely in heavy rain; use LiDAR + camera only. The safety margin for rear/side coverage is increased by reducing speed to ≤ 1.5 m/s.

**Prevention:**
- Mount ultrasonics at ≥ 20° upward tilt to reduce ground-bounce multipath.
- Use sensors with temperature compensation (HC-SR04 does not have this; use MaxBotix MB1240 or Microsonic mic+600 which have better noise rejection).
- Add conformal coating to the sensor face to reduce water adhesion.

---

### 2.12 Ultrasonic Sensors — Crosstalk Between Sensors

**What happens:** When multiple ultrasonic sensors fire simultaneously, one sensor's pulse can be detected by an adjacent sensor as a close-range echo, creating phantom detections at the wrong distance.

**Detection:**
- If sensors are fired simultaneously and one is at a distance where crosstalk is possible (< 1 m spacing), the return times will be inconsistent with physical geometry. A detected range that is shorter than the physical distance between sensors is a crosstalk indicator.

**Immediate mitigation:**
- Time-multiplex ultrasonic sensor firing: fire only one sensor at a time, with a blind time of 25 ms between firings (at 340 m/s sound speed, 25 ms covers ≥ 4.25 m range before the next firing).
- Use frequency-diverse sensors if simultaneous operation is needed.

**Backup plan:**
- LiDAR provides coverage for the same angles — disable any ultrasonic showing consistent crosstalk artifacts.

**Prevention:**
- Always implement time-multiplexed firing in the sensor driver. Never fire all sensors simultaneously.
- Group sensors by physical angle: fire sensors pointing in different directions in one cycle, reducing the echo return probability to adjacent sensors.

---

### 2.13 Motor Controller — Overcurrent Fault

**What happens:** The motor controller (e.g., Roboteq HDC2460, Kelly KLS-S, or Curtis 1232E on a typical golf cart) detects a phase current exceeding its limit. This can be triggered by: cart getting stuck in mud, sudden manual steering input against the drive direction, or a software command requesting torque faster than the speed ramp allows. On overcurrent, the controller latches a fault code and disables motor output.

**Detection:**
- Monitor motor controller status register via CAN. The fault bit for `OVERCURRENT` will be set.
- Check motor phase current via CAN telemetry: pre-fault current rise rate (dI/dt) > 50 A/ms is a warning sign.
- Sense wheel speed vs. motor command discrepancy: if commanding 100% torque but wheel speed = 0, probable mechanical lockup causing overcurrent.

**Immediate mitigation:**
- Clear the fault by sending a CAN reset command. If the fault re-latches within 5 s, do not clear again — persistent overcurrent indicates a mechanical problem (stuck wheel, debris in motor).
- After one automatic reset, apply a 30-second timeout before allowing the next reset. This prevents thermal damage from repeated overcurrent events.
- If overcurrent is on startup (rolling inertia): ensure motor command ramps from 0 (use the controller's ramp parameter, typically 500 ms 0→100%).

**Backup plan:**
- If the motor controller stays faulted after one reset: halt, engage the mechanical brake (if equipped), alert operator.

**Prevention:**
- Configure the motor controller's current limit to ≤ 90% of its rated peak current, leaving headroom for transients.
- Set the acceleration ramp to ≥ 1 s for 0–100% to prevent inrush.
- Mount current sensors on the battery lines for independent monitoring — allows cross-checking the controller's fault report.
- Annual inspection: check motor brush wear (if brushed), bearing condition, and debris in motor cooling slots.

---

### 2.14 Motor Controller — CAN Node Offline / Firmware Reboot Mid-Drive

**What happens:** Some motor controllers (particularly those running Linux or FreeRTOS internally) can reboot their firmware due to a watchdog trigger, firmware bug, or brownout. During the reboot (~2–5 s), the CAN node goes offline. If the cart is in motion, it enters an uncontrolled coasting state.

**Detection:**
- Monitor the motor controller CAN heartbeat (SDO/PDO at 10 Hz). If heartbeat is missed for > 200 ms, the node is offline.
- Track CAN node state via CANopen NMT: `PRE-OPERATIONAL → OPERATIONAL` transitions indicate a reboot.
- Cross-reference wheel encoder velocity with motor command: if velocity > 0 and motor command = 0, the cart is coasting without control.

**Immediate mitigation:**
- On motor controller heartbeat loss: immediately command brake via a redundant channel (CAN backup bus, or a dedicated GPIO-controlled brake solenoid that activates on loss of a PS GPIO "brake off" signal).
- **Critical design rule:** the motor controller's onboard "no-command timeout" (hold-off timer) must be set to ≤ 200 ms. This means the controller applies regenerative braking on its own if it receives no valid speed command for 200 ms. Verify this in commissioning.

**Backup plan:**
- Hardware brake solenoid controlled by the heartbeat-MCU: if the MCU sees no heartbeat from either the motor controller or the KV260 for > 200 ms, it applies the mechanical brake. This is the last line of defense.

**Prevention:**
- Use a motor controller from a vendor with a proven automotive-grade MCU (not a Linux-based one for safety-critical motion control).
- Keep motor controller firmware version locked — do not auto-update in the field.
- Provide the motor controller with a dedicated, filtered 12V or 24V supply to prevent brownout reboot (see §3.1).

---

### 2.15 48V Battery — Undervoltage During Acceleration (Brownout to Kria PS)

**What happens:** A fully loaded golf cart accelerating up a hill can draw 150–300 A peak from the 48V battery. If the battery's internal resistance is high (old/cold cells) or the BMS limits output current, the terminal voltage drops transiently. If the 48V→5V DC-DC converter for the Kria KV260 is not sized for this voltage sag and lacks adequate bulk capacitance, the KV260's PS power rails can dip, causing a PMU undervoltage lockout (UVLO) or DDR memory errors.

**Detection:**
- Monitor 48V bus voltage via ADC (a simple resistor divider + PS ADC). Log voltage at 100 Hz. Flag if voltage drops below 42V (10% sag) or below 38V (20% sag, brown-out risk).
- Monitor the 5V rail to the KV260 with a comparator: if it drops below 4.75V, generate an interrupt to the PS.
- The PMU logs UVLO events: check PMU error log via JTAG/UART after any unexpected reboot.

**Immediate mitigation:**
- When 48V drops below 42V during motion: immediately reduce motor torque command by 50% to reduce current draw. This breaks the sag feedback loop.
- If 5V rail drops below 4.75V: initiate a controlled stop (write zero speed command to motor controller before the system resets itself).

**Backup plan:**
- Add a 1,000 µF–4,700 µF bulk capacitor bank on the 5V KV260 input rail. This provides ~5–20 ms of holdup time, sufficient for a soft stop.
- Use a supercapacitor (10–50 F at 5.5V, e.g., Eaton PowerStore) on the KV260 input — provides seconds of holdup. See also §3.3.

**Prevention:**
- Use a wide-input DC-DC converter rated to operate from 36V–60V input (covers deep discharge to brownout).
- Size the converter for 2× expected current draw with 20% derating.
- Battery maintenance: replace pack if internal resistance exceeds 50% of new spec (measure monthly with a battery analyzer).
- Use pre-charge resistors to limit initial current inrush when connecting the battery.

---

### 2.16 E-Stop Relay — Contact Welding (Most Dangerous Failure)

**What happens:** The e-stop relay is a normally-open (NO) safety relay that interrupts power to the motor controller. If the relay contacts weld closed (due to contact arcing at high current), pulling the e-stop cord or pressing the e-stop button has no effect — the cart continues moving. Contact welding occurs when a relay rated for DC switching is used at DC voltages > its arc-quench rating, or when it switches current above its rating.

**This is the most dangerous single failure mode in the system.**

**Detection:**
- Welded contacts cannot be detected electrically without a secondary monitoring circuit.
- Implement a contact monitor: use a small-signal current transformer or a voltage divider across the relay output to detect whether power is still flowing after the relay is commanded open. If power flows for > 50 ms after the relay coil is de-energized, declare a weld fault.
- An alternative: use a safety relay module (e.g., Pilz PNOZ, SICK, or Schmersal) which performs self-checking of contact status.
- Annual maintenance: physically inspect relay contacts and replace if any discoloration or pitting is observed.

**Immediate mitigation:**
- None available during a welding event — once welded, the hardware e-stop is defeated.
- **Second line of defense:** a motor controller software e-stop (CAN command) and a separate contactor on the battery main lead (a different relay) that can still interrupt power.
- Design principle: use at least two relays in series for the e-stop circuit, so both must weld simultaneously for the e-stop to be defeated. The probability of both welding simultaneously is P² ≈ 10⁻⁸ vs. 10⁻⁴ for a single relay.

**Backup plan:**
- Two-relay series architecture is not a backup — it is mandatory for a vehicle operating near humans.
- Mechanical brake (independent of motor power) operated by its own solenoid on a separate circuit is the final backup.

**Prevention:**
- Use DC-rated contactors (e.g., Albright SW series, TE/Kilovac EV200), not AC relays at DC. DC arcs are much harder to quench; a relay must be rated for 48V DC switching.
- Never exceed 80% of the relay's rated DC switching current.
- Add a snubber (RC or TVS) across the relay contacts to suppress arcs.
- Annual relay replacement regardless of apparent condition — treat relays as consumables.
- Use a dual-coil forced-guided (mirror) safety relay where the NC contacts in the monitoring circuit prove the NO contacts are open.

---

### 2.17 E-Stop Relay — Coil Burnout

**What happens:** The relay coil is energized continuously to hold the cart in motion (NC = e-stop active, coil de-energized). But if the design uses NO (normally open) contacts with the coil energized to allow motion, a coil burnout means the relay fails safe (opens). If using NO with continuous coil energization and the coil burns out, the cart stops — this is a fail-safe design. However, if the design uses NC contacts (coil energized to stop), a coil burnout means the e-stop can never activate — catastrophic.

**Detection:**
- Monitor relay coil current with a small series resistor and ADC: a nominal 12V relay coil at 400 mA should read ~400 mA. A burned coil reads 0 mA with 12V applied.
- Use a relay driver with fault detection (e.g., DRV8840 for coil driving with open-load detection).

**Immediate mitigation:**
- Fail-safe design: use normally-open contacts with coil de-energized = stopped. A coil burnout then fails to stop (not to run). This is the correct safety design.
- Monitor coil current; if 0 mA when commanded on, halt the cart immediately via the second relay.

**Prevention:**
- Use a relay driver with coil economy circuit (e.g., initial pull-in at 12V, hold at 6V) to reduce coil temperature.
- Mount the relay away from heat sources; use a heatsink if necessary.
- Design for coil de-energized = safe state (normally-open contacts for the motor enable circuit).

---

### 2.18 SD Card / eMMC Wear — Filesystem Corruption

**What happens:** The root filesystem is on the KV260's SD card or eMMC (if the SOM option is populated). Heavy write workloads (ROS2 bag recording, logging, slam maps) wear out the flash. When the NAND endurance limit is approached, write operations fail silently (the flash controller remaps around bad blocks), and eventually the filesystem becomes inconsistent. After an unclean shutdown (power loss), journal replay can fail on a worn device, leaving the system unable to boot.

**Detection:**
- Monitor eMMC/SD health via `mmc extcsd read /dev/mmcblk0` — look for `PRE_EOL_INFO` (0x01 = normal, 0x02 = warning, 0x03 = urgent). Log this at startup.
- For SD cards, monitor `dmesg` for `mmcblk0: error −5` or `I/O error` messages.
- Track filesystem error counter: `tune2fs -l /dev/mmcblk0p2 | grep "Mount count"` — excessive dirty unmounts indicate frequent power loss.

**Immediate mitigation:**
- Mount the root filesystem with `noatime,nodiratime,commit=60` to reduce write amplification.
- Use a separate, write-intensive partition for logs and ROS2 bags, with its own filesystem that can be reformatted without affecting the boot partition.
- On first sign of eMMC wear warnings (`PRE_EOL_INFO = 0x02`): schedule replacement within 30 days.

**Backup plan:**
- Keep a complete SD image (created with `dd`) ready for rapid reflash. Test the reflash procedure quarterly.
- Use a TFTP/NFS boot for field recovery: the KV260 can boot over Ethernet from a laptop running a TFTP server if the SD card fails completely.

**Prevention:**
- Use industrial-grade eMMC or SD with SLC NAND (much longer endurance: 100,000 cycles vs. 3,000).
- Mount temporary filesystems (`/tmp`, `/var/run`, `/var/lock`) as `tmpfs` — these are write-intensive and do not need to persist across reboots.
- Implement a log rotation policy that keeps total log write rate below 100 MB/day.
- Perform a controlled shutdown (systemd `poweroff`) before cutting power — this ensures the filesystem journal is flushed. The external watchdog MCU can send a shutdown signal to the KV260 before cutting power.

---

## 3. Power Failures

### 3.1 48V→5V DC-DC Converter Failure

**What happens:** The DC-DC converter supplying 5V to the KV260 fails. Failure modes: output short (output goes to 0V immediately), output open (gradual voltage droop), or regulation loss (output oscillates or drifts). A 5V output short causes the KV260 to power off immediately — the cart loses all intelligence and coasts.

**Detection:**
- Monitor the 5V rail with a comparator + PS GPIO (if still running) and an independent voltage supervisor IC (e.g., TPS3836, MCP101) that holds the KV260 `PS_POR_B` reset line low when V < 4.75V.
- The heartbeat-MCU monitors 5V independently. If 5V is lost, the MCU applies the brake.
- Measure converter output voltage at startup and log continuously.

**Immediate mitigation:**
- Hardware: on 5V loss, the KV260 resets. The heartbeat-MCU (powered from 12V or directly from 48V via its own smaller converter) detects KV260 heartbeat loss and activates the mechanical brake within 200 ms.
- Software: before any high-load operation (hill climb), verify 5V rail is stable for ≥ 500 ms.

**Backup plan:**
- Keep a spare DC-DC converter module in the maintenance kit — these are field-replaceable in < 10 minutes.
- Supercapacitor bank on 5V rail (§3.3) provides seconds of holdup for a controlled shutdown.

**Prevention:**
- Use a converter rated for 2× the expected continuous load (not peak). KV260 at full load: ~20W → use a 40W converter minimum.
- Input filter: 100 µH series inductor + 470 µF capacitor on the 48V input to the converter, to block motor switching transients.
- Use a converter with under-voltage, over-voltage, and over-temperature protection (not a bare switching regulator with no protection).
- Derate: operate the converter at ≤ 60% of its rated output at the maximum ambient temperature.

---

### 3.2 PS Power Sequencing Violation (3.3V Before 1.8V)

**What happens:** The Zynq UltraScale+ MPSoC requires a specific power sequencing order: 1.8V (VCC_PSINTLV, VCCO_PSDDR) must be stable before 3.3V (VCCO_PSMIO, VCCO_PSIO). On the KV260 SOM, the PMIC (TPS6508x) handles this automatically — but only if powered from the correct input rail. If the 5V input glitches or the PMIC is replaced with a non-identical part, the sequence can be violated, causing BIST failures, DDR training failures, or permanent latch-up of the MPSoC.

**Detection:**
- The KV260 PMIC has an I2C interface (`/dev/i2c-0`) that exposes power-good (PG) status for each rail. At boot, read all PG bits and verify sequence before proceeding.
- Use PMBus commands to read the PMIC fault registers: `pmbus_read_byte_data` with `FAULT_RESPONSE` register.
- In the FSBL: verify all required power domains are healthy before releasing APU reset.

**Immediate mitigation:**
- If PS sequencing violation is detected at runtime (via PMIC status): immediately halt all processes and power off gracefully. A sequencing violation that caused latch-up requires a full power cycle.
- Never attempt a soft-reboot (systemd reboot) after a sequencing violation — the chip may be in an inconsistent state. Only a full power cycle (cutting input power) will reset the PMIC and start a clean sequence.

**Backup plan:**
- Replace the KV260 SOM if latch-up has occurred and the system does not recover after power cycle. The PMIC and MPSoC are not field-repairable.

**Prevention:**
- Do not modify the KV260's onboard power circuitry. Use the SOM as designed.
- If adding external loads to the KV260's power rails, use load switches that connect after the PMIC's PG signal — never before.
- Provide clean, stable 5V to the KV260 (ripple < 50 mV peak-to-peak). Use a low-output-impedance converter with good transient response.

---

### 3.3 Supercapacitor for Logger Flush — Doesn't Hold Charge / Fails to Deliver

**What happens:** A supercapacitor bank (e.g., 10 F, 5.5V) is used to power the KV260 for 1–3 seconds after main power is cut, allowing the logger to flush its ring buffer to the SD card and issue a clean unmount. If the supercapacitor is degraded (capacitance < 50% of nominal, internal resistance too high), it cannot deliver enough current to hold the 5V rail during flush, and the filesystem is dirtied.

**Common degradation modes:**
- Electrolyte leakage (reduces capacitance).
- Self-discharge rate increase with age (months of storage at elevated temperature).
- ESR (equivalent series resistance) increase — limits discharge current even if capacitance is acceptable.

**Detection:**
- Self-test at startup: charge the supercap fully, then switch to it and measure voltage after 500 ms. If voltage drops below 4.5V in 500 ms under a known dummy load (100 mA), the supercap is degraded.
- Measure ESR directly with an LCR meter during maintenance. ESR > 1Ω for a 10F supercap is too high.
- Monitor supercap voltage continuously (small bleeder resistor + ADC). Self-discharge > 10% per hour at 25°C indicates internal leakage.

**Immediate mitigation:**
- If supercap self-test fails at boot: log a warning but allow operation. Increase the frequency of periodic `sync` calls to reduce the data at risk during unexpected power loss.
- Mount the logger ring buffer in `tmpfs` and use an fsync-based write policy: flush every 1 s to SD, not on supercap power-fail only.

**Backup plan:**
- Without supercap holdup: implement a "power fail interrupt" from the DC-DC converter (most include a PFO or PGOOD output). On PFO, write a sync marker to the log and issue `sync; umount -l /data`. Total time needed: < 200 ms, feasible with PFO if the 5V rail has ≥ 100 mF of bulk capacitance for holdup.

**Prevention:**
- Use a supercapacitor module with a built-in voltage balancer (for multi-cell stacks) and a dedicated charge controller IC (e.g., CAP-XX GY217).
- Replace supercapacitors every 3 years or if the self-test fails — they are inexpensive.
- Keep the supercap storage temperature below 40°C; high temperature is the primary aging accelerant.
- Size the supercap for 3× the energy needed for the flush — provides margin for cold temperature derating and aging.

---

## 4. Summary Risk Table

> **Probability:** L=Low (<1×/year), M=Medium (1–12×/year), H=High (monthly or more likely)  
> **Severity:** 1=Minor (log entry), 2=Degraded (reduced speed/function), 3=Halt (safe stop), 4=Dangerous (potential injury/damage)

| # | Failure | Probability | Severity | Detection | Mitigation | Backup |
|---|---------|------------|---------|-----------|-----------|--------|
| 1.1 | Timing violation in PL synthesis | L | 2–3 | WNS in build log; golden-vector check | Block build on WNS < 0 | 50 MHz safe bitstream |
| 1.2 | Bitstream corruption (SD/eMMC) | M | 3 | SHA-256 on boot; DONE pin check | Read-only /boot mount | Two-slot SD + QSPI safe-park |
| 1.3 | PL won't program (.xclbin load fail) | M | 3 | fpga0/state; XRT error code | Retry once, then CPU-only mode | PS-only obstacle avoidance |
| 1.4 | AXI bus lockup | M | 3–4 | AXI watchdog IP; SW control loop timeout | PL reset via PCAP; CAN 0 m/s | Heartbeat MCU pulls e-stop |
| 1.5 | Clock domain crossing metastability | L | 2–4 | CDC analysis in CI; pattern test | Treat as PL reset | CPU-only mode |
| 1.6 | FPGA thermal shutdown | M | 3 | SYSMON temperature; threshold alerts | Reduce PL duty; halt at 90°C | Heartbeat MCU detects PS slowdown |
| 1.7 | BRAM SEU (single event upset) | L | 1–3 | SEM IP error counter; CRC check | SEM auto-corrects; reload on DBERR | Reload weights from PS DDR |
| 1.8 | FINN IP timing (100 MHz) | M | 2–3 | WNS in build; golden-vector test | Run at 50 MHz | Pre-built 50 MHz backup bitstream |
| 1.9 | PL reset doesn't deassert | L | 3 | fpga0/state; dmesg | PMU IPI reset; full power cycle | CPU-only mode |
| 2.1 | CAN transceiver failure | M | 3–4 | CAN error counters; bus-off state | Auto-recover once; halt if fails | Motor controller timeout = 0 m/s |
| 2.2 | CAN termination/ground loop | M | 2–3 | CANH−CANL DC offset; CRC errors | Isolate transceiver; fix wiring | Motor controller timeout = 0 m/s |
| 2.3 | LiDAR motor failure | L | 3 | Scan rate < 5 Hz; motor RPM | Restart motor once; halt | Ultrasonic + IMU dead-reckoning |
| 2.4 | LiDAR USB disconnect | H | 3 | Topic timestamp gap > 500 ms | Auto USB reset; halt if fails | Ultrasonic + IMU dead-reckoning |
| 2.5 | IMU I2C/SPI hang | M | 2–3 | EIO error; topic rate drop | Bus recovery; power-cycle IMU | GPS + odometry 2D attitude |
| 2.6 | IMU vibration saturation/drift | M | 2 | Covariance growth; gyro clipping | Reduce speed; reset to GPS-only | GPS heading from two positions |
| 2.7 | GPS satellite loss | H | 2–3 | HDOP > 2.5; sat count < 4 | Dead-reckoning ≤ 30 s | Pre-mapped canopy zones |
| 2.8 | NTRIP RTK stream drop | H | 2–3 | fix_quality; correction age | Reconnect; degrade to Float | Local LoRa base station |
| 2.9 | Encoder optical contamination | H | 2 | Velocity discrepancy vs. IMU | Use single encoder + GPS | GPS velocity estimation |
| 2.10 | Encoder connector vibration | M | 2 | Velocity spike filter; open-circuit detect | Rate-limiter filter; declare unhealthy | GPS velocity estimation |
| 2.11 | Ultrasonic false echoes (wet) | H | 1–2 | LiDAR cross-reference; rain detect | Raise amplitude threshold | LiDAR + camera only in rain |
| 2.12 | Ultrasonic crosstalk | M | 1–2 | Range < sensor spacing | Time-multiplex firing | LiDAR covers same angles |
| 2.13 | Motor controller overcurrent | M | 3 | CAN fault bit; current telemetry | Clear once; timeout before retry | Mechanical brake |
| 2.14 | Motor controller reboot mid-drive | L | 4 | CAN heartbeat loss; NMT state | GPIO brake solenoid; heartbeat MCU | Mechanical brake |
| 2.15 | 48V brownout to Kria PS | M | 3–4 | 48V ADC monitor; 5V comparator | Reduce torque; bulky cap holdup | Supercapacitor + heartbeat MCU brake |
| 2.16 | E-stop relay contact welding | L | 4 | Contact monitor circuit; annual inspect | Second relay in series | Mechanical brake (independent circuit) |
| 2.17 | E-stop relay coil burnout | L | 3–4 | Coil current monitor (ADC) | Fail-safe design (NC = run = wrong!) | Second relay; mechanical brake |
| 2.18 | SD/eMMC filesystem corruption | M | 3 | PRE_EOL_INFO; fsck; dmesg I/O errors | noatime; tmpfs for logs | DD image; TFTP boot |
| 3.1 | 48V→5V converter failure | L | 4 | Heartbeat MCU monitors 5V | MCU applies brake; spare converter | Supercapacitor holdup |
| 3.2 | PS power sequencing violation | L | 3–4 | PMIC I2C PG bits; FSBL check | Halt + full power cycle only | Replace SOM if latch-up |
| 3.3 | Supercapacitor fails to deliver | M | 2–3 | Startup self-test; ESR measurement | Periodic fsync; PFO interrupt | Bulk capacitance + sync on PFO |

---

## 5. Boot Sequence Checklist

Use this checklist at every startup before allowing autonomous motion:

```
[ ] 1. 48V battery voltage > 44V (> 90% state of charge)
[ ] 2. 5V rail to KV260 stable (≥ 4.9V for ≥ 500 ms)
[ ] 3. PMIC power-good for all rails (I2C check)
[ ] 4. KV260 Linux boot complete (SSH accessible)
[ ] 5. fpga0/state == operating (PL programmed)
[ ] 6. PL golden-vector self-test passes
[ ] 7. AXI self-test: write/read to PL scratch register succeeds
[ ] 8. SEM IP active, error count == 0 at boot
[ ] 9. SYSMON temperature < 70°C
[ ] 10. CAN bus-off count == 0 on can0
[ ] 11. Motor controller heartbeat received on CAN
[ ] 12. Motor controller fault register == 0
[ ] 13. LiDAR scan rate ≥ 10 Hz
[ ] 14. IMU /imu/data publishing at ≥ 100 Hz
[ ] 15. GPS fix_quality ≥ 1 (preferably 4 = RTK Fixed)
[ ] 16. Both wheel encoders reporting velocity > 0 at ≥ 0.1 m/s (slow manual push test)
[ ] 17. E-stop circuit test: pull e-stop, verify motor controller goes offline on CAN
[ ] 18. E-stop contact monitor shows open when e-stop is pulled
[ ] 19. Supercapacitor self-test: holds ≥ 4.5V for ≥ 500 ms under 100 mA load
[ ] 20. Heartbeat MCU test: disconnect KV260 heartbeat GPIO, verify brake actuates within 200 ms
```

**All 20 checks must pass before the cart enters autonomous mode.**

---

*Document last updated: 2026-12-24. Review when any new sensor, motor controller, or FPGA IP is added to the platform.*

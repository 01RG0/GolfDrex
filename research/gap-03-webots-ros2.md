# Gap-03: Webots + ROS 2 Integration

> Research date: 2026-12-24
> Scope: concrete install steps, compatible versions, sensor bridge configuration,
> vehicle PROTO selection, headless mode, and sim-time mapping for the GolfDrex
> autonomous golf cart project (Kria KV260 / ROS 2 Humble / Ubuntu 22.04).

---

## 1. Compatible versions

| Component | Version | Notes |
|-----------|---------|-------|
| Webots | **R2023b** (June 2023) | Confirmed compatible with ROS 2 Humble. R2025a is the next release (Cyberbotics skipped a 2024 release). |
| webots\_ros2 (apt) | **2025.0.1** (Humble index) | Installed as `ros-humble-webots-ros2`; bundles `webots_ros2_driver`. |
| ROS 2 | Humble Hawksbill | Ubuntu 22.04 LTS target. |

> **No R2024a exists.** Webots went R2023b → R2025a. If you install Webots via the
> Cyberbotics APT repo it will pull the latest compatible release; pin to R2023b for
> reproducibility.

Sources:
- [Webots R2023b blog](https://cyberbotics.com/doc/blog/Webots-2023-b-release)
- [Webots releases on GitHub](https://github.com/cyberbotics/webots/releases)
- [ROS 2 Humble – Webots overview](https://docs.ros.org/en/humble/Tutorials/Advanced/Simulators/Webots/Simulation-Webots.html)
- [webots\_ros2 Humble package index](https://index.ros.org/r/webots_ros2/)

---

## 2. Installation on Ubuntu 22.04 (Humble)

### 2a. Install Webots (via Cyberbotics APT repo – preferred)

```bash
# Add Cyberbotics signing key
sudo mkdir -p /etc/apt/keyrings
sudo wget -q -O /etc/apt/keyrings/Cyberbotics.asc https://cyberbotics.com/Cyberbotics.asc

# Add repo
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/Cyberbotics.asc] \
  https://cyberbotics.com/debian binary-amd64/" \
  | sudo tee /etc/apt/sources.list.d/Cyberbotics.list

sudo apt update
sudo apt install webots        # installs latest (R2023b or newer)
```

Alternatively, install a specific `.deb` directly:

```bash
# R2023b specific deb (verify filename on github.com/cyberbotics/webots/releases)
wget https://github.com/cyberbotics/webots/releases/download/R2023b/webots_R2023b_amd64.deb
sudo apt install ./webots_R2023b_amd64.deb
```

### 2b. Install webots\_ros2

```bash
source /opt/ros/humble/setup.bash
sudo apt install ros-humble-webots-ros2
```

This installs the following sub-packages:
- `webots_ros2_driver` – the core ROS 2 ↔ Webots bridge (device plugins, Ros2Supervisor)
- `webots_ros2_control` – ros2\_control hardware interface
- `webots_ros2_msgs` – custom message/service types
- `webots_ros2_slam` – convenience SLAM launch files

### 2c. Build from source (optional, for HEAD fixes)

```bash
mkdir -p ~/webots_ws/src
cd ~/webots_ws/src
git clone --recurse-submodules https://github.com/cyberbotics/webots_ros2.git
cd ..
source /opt/ros/humble/setup.bash
rosdep install --from-paths src --ignore-src --rosdistro humble -y
colcon build --symlink-install
source install/setup.bash
```

Sources:
- [ROS 2 Humble – Installation (Ubuntu)](https://docs.ros.org/en/humble/Tutorials/Advanced/Simulators/Webots/Installation-Ubuntu.html)
- [Webots installation procedure](https://cyberbotics.com/doc/guide/installation-procedure)
- [webots\_ros2 Getting Started wiki](https://github.com/cyberbotics/webots_ros2/wiki/Getting-Started)

---

## 3. Vehicle PROTO — golf cart proxy

Webots ships **no golf cart PROTO**. The closest available Ackermann vehicles are:

| PROTO | Wheelbase | Track (F/R) | Notes |
|-------|-----------|-------------|-------|
| **CitroenCZero** | 2.55 m | 1.31 / 1.27 m | Smallest full-car model; compact EV; best geometry proxy |
| CitroenCZeroSimple | 2.55 m | same | Reduced physics; faster sim |
| AckermannVehicle (abstract) | user-defined | user-defined | Bare base class; build from scratch |

A typical golf cart: wheelbase ≈ 1.5–2.0 m, track ≈ 1.1–1.3 m, max speed ≈ 25 km/h.

### Recommended approach

Use `CitroenCZeroSimple` as the starting mesh (simplest physics) and override its
Ackermann fields to golf-cart scale. The `Car` PROTO exposes `wheelbase`,
`trackFront`, `trackRear`, `minSteeringAngle`, and `maxSteeringAngle` as PROTO
fields — no C++ required.

Example override in your world file:

```vrml
CitroenCZeroSimple {
  translation 0 0 0.4
  rotation 0 0 1 0
  name "golf_cart"
  wheelbase 1.8          # override: golf cart ~1.8 m
  trackFront 1.15        # override
  trackRear  1.12        # override
  maxSpeed   7.0         # ~25 km/h in m/s
  extensionSlot [
    # sensors go here
  ]
}
```

For a fully custom PROTO, derive from `AckermannVehicle` with your own mesh in
`extensionSlot`. The `AckermannVehicle` base class auto-computes wheel positions
from `wheelbase` / `trackFront` / `trackRear`.

Sources:
- [Webots automobile PROTO nodes](https://cyberbotics.com/doc/automobile/proto-nodes)
- [AckermannVehicle PROTO reference](https://github.com/cyberbotics/webots-doc/blob/master/automobile/ackermannvehicle.md)
- [Citroen PROTO directory](https://github.com/cyberbotics/webots/tree/master/projects/vehicles/protos/citroen)
- [Generic vehicle PROTO directory](https://github.com/cyberbotics/webots/tree/master/projects/vehicles/protos/generic)

---

## 4. Sensor bridge configuration

The `webots_ros2_driver` reads a URDF `<robot>` tag at launch; devices are declared
with `<device>` or `<plugin>` tags inside it. The `reference` attribute must match
the Webots device name set in the PROTO `extensionSlot`.

### 4a. 2D LiDAR → `sensor_msgs/LaserScan`

Webots Lidar node with `numberOfLayers 1` publishes a `LaserScan` on the primary
topic (first layer). Set `numberOfLayers` to 1 in the PROTO to match the RPLIDAR A2M12.

**URDF device tag:**

```xml
<device reference="lidar" type="Lidar">
  <ros>
    <topicName>/scan</topicName>
    <updateRate>15</updateRate>       <!-- Hz; RPLIDAR A2M12 runs 5–15 Hz -->
    <frameName>laser_frame</frameName>
    <alwaysOn>true</alwaysOn>
  </ros>
</device>
```

**Webots PROTO slot (inside `extensionSlot`):**

```vrml
Lidar {
  name "lidar"
  horizontalResolution 360
  fieldOfView 6.2832          # 2π = full 360°
  numberOfLayers 1
  minRange 0.15
  maxRange 12.0               # RPLIDAR A2M12 max range
  noise 0.02
  translation 0 0 0.3         # mount height above vehicle origin
}
```

Nav2 AMCL expects the topic `/scan` with frame `laser_frame`; the URDF `<frameName>`
field controls the frame published in the LaserScan header.

### 4b. GPS → `sensor_msgs/NavSatFix`

The GPS device publishes `NavSatFix` automatically **when** the Webots world
`WorldInfo.coordinateSystem` is set to `"NWU"` (default) **and** the GPS node's
`gpsCoordinateSystem` field is `"WGS84"`. With `"local"` it publishes `PointStamped`.

```xml
<device reference="gps" type="GPS">
  <ros>
    <topicName>/gps/fix</topicName>
    <updateRate>5</updateRate>
    <alwaysOn>true</alwaysOn>
  </ros>
</device>
```

```vrml
GPS {
  name "gps"
  gpsCoordinateSystem "WGS84"   # required for NavSatFix output
  noise 1.5                      # metres; matches typical consumer GPS
  translation 0 0 0.5
}
```

> **Coordinate frame note.** Webots GPS gives latitude/longitude/altitude in WGS84.
> For Nav2 / `robot_localization` you must fuse this via an EKF node with
> `navsat_transform` to get a usable `map` → `odom` → `base_link` chain.
> The `robot_localization` package (already in Humble) handles this.

### 4c. IMU → `sensor_msgs/Imu`

Webots has no single "IMU" device; the `Ros2IMU` plugin fuses three separate nodes:
`InertialUnit` (orientation), `Gyro` (angular velocity), `Accelerometer` (linear
acceleration).

```xml
<plugin type="webots_ros2_driver::Ros2IMU">
  <topicName>/imu/data</topicName>
  <updateRate>100</updateRate>
  <inertialUnitName>inertial_unit</inertialUnitName>
  <gyroName>gyro</gyroName>
  <accelerometerName>accelerometer</accelerometerName>
  <frameName>imu_frame</frameName>
</plugin>
```

```vrml
# In extensionSlot:
InertialUnit { name "inertial_unit" noise 0.001 }
Gyro         { name "gyro"          noise 0.01  }
Accelerometer{ name "accelerometer" noise 0.1   }
```

### 4d. Wheel encoders → `sensor_msgs/JointState` (via ros2\_control)

The standard path is to use `webots_ros2_control` with a `PositionSensor` on each
wheel joint. The hardware interface publishes `JointState` and responds to
`VelocityController` or `DiffDriveController` commands.

Alternatively, read encoder counts directly in a custom Python controller:

```python
encoder = robot.getDevice("wheel_encoder_fl")
encoder.enable(timestep)
# encoder.getValue() → radians accumulated
```

### 4e. Ultrasonic → `sensor_msgs/Range`

```xml
<device reference="us_front" type="DistanceSensor">
  <ros>
    <topicName>/ultrasonic/front</topicName>
    <updateRate>10</updateRate>
  </ros>
</device>
```

Sources:
- [webots\_ros2 Devices Reference wiki](https://github.com/cyberbotics/webots_ros2/wiki/References-Devices)
- [ROS 2 Humble – Advanced simulation setup](https://docs.ros.org/en/humble/Tutorials/Advanced/Simulators/Webots/Setting-Up-Simulation-Webots-Advanced.html)

---

## 5. Launch file skeleton

```python
# golf_cart_sim/launch/sim_launch.py
from launch import LaunchDescription
from launch_ros.actions import Node
from webots_ros2_driver.webots_launcher import WebotsLauncher
from webots_ros2_driver.webots_controller import WebotsController

def generate_launch_description():
    webots = WebotsLauncher(
        world="$(find golf_cart_sim)/worlds/golf_cart.wbt",
        ros2_supervisor=True,   # spawns Ros2Supervisor → publishes /clock
    )

    robot_driver = WebotsController(
        robot_name="golf_cart",
        parameters=[
            {"robot_description": "$(find golf_cart_sim)/urdf/golf_cart.urdf"},
            {"use_sim_time": True},
        ],
    )

    return LaunchDescription([webots, robot_driver])
```

---

## 6. Headless / server mode

Webots requires OpenGL for sensor rendering (LiDAR, cameras). True headless needs a
virtual framebuffer (`xvfb`).

**Install Xvfb:**

```bash
sudo apt install xvfb
```

**Run headless (CI / training data generation):**

```bash
xvfb-run --auto-servernum \
  webots --mode=fast --no-rendering --stdout --stderr --minimize --batch \
  /path/to/golf_cart.wbt
```

| Flag | Effect |
|------|--------|
| `--mode=fast` | Runs as fast as CPU allows, ignoring wall clock |
| `--no-rendering` | Disables 3-D rendering (GUI window invisible); sensor data still computed |
| `--batch` | Suppresses all dialogs; exits on world-end |
| `--minimize` | Minimizes the window on X display |
| `--stdout` / `--stderr` | Redirects robot controller output to the terminal |

> `--no-rendering` **does not** disable sensor physics. LiDAR rays, GPS, and IMU
> continue to work. Only the visual window is skipped.

**Docker pattern:**

```dockerfile
RUN apt-get install -y xvfb
ENV DISPLAY=:99
CMD Xvfb :99 -screen 0 1024x768x24 & \
    sleep 1 && \
    ros2 launch golf_cart_sim sim_launch.py
```

Sources:
- [Webots installation procedure (headless section)](https://github.com/cyberbotics/webots/blob/master/docs/guide/installation-procedure.md)
- [StackOverflow: headless Webots](https://stackoverflow.com/questions/58208419/does-webots-have-headless-mode)

---

## 7. `wb_robot_step()` ↔ ROS 2 time

### How it works

```
WorldInfo { basicTimeStep 32 }   # milliseconds; global sim clock tick

# In Python controller:
timestep = int(robot.getBasicTimeStep())   # = 32 ms
while robot.step(timestep) != -1:
    # one sim step = 32 ms of simulated time
    scan = lidar.getRangeImage()
    # publish to ROS topics here
```

- `wb_robot_step(T)` advances the sim by `T` ms and blocks until complete.
- `T` **must** be a multiple of `basicTimeStep`.
- Recommended `basicTimeStep`: **32 ms** (matches the value from `05-training-pipeline.md`;
  gives 31 Hz — adequate for RPLIDAR at 10–15 Hz and Nav2 at 20 Hz).

### ROS 2 sim time

The `Ros2Supervisor` node (enabled via `ros2_supervisor=True` in `WebotsLauncher`)
publishes `/clock` driven by the Webots sim clock. All other nodes must use:

```yaml
# Any node's parameter file:
use_sim_time: true
```

or in the launch file:

```python
Node(
    package="nav2_amcl",
    executable="amcl",
    parameters=[{"use_sim_time": True}],
)
```

**Wall clock vs sim clock:**

| Mode | Webots `--mode` | `/clock` rate | Use case |
|------|----------------|---------------|----------|
| Realtime | `realtime` | 1× wall clock | Manual testing |
| Fast | `fast` | as fast as CPU | Training data gen, CI |

Sources:
- [Ros2Supervisor rolling docs](https://docs.ros.org/en/rolling/Integrations-and-related/Simulators/Webots/Simulation-Supervisor.html)
- [StackOverflow: wb\_robot\_step timestep](https://stackoverflow.com/questions/56953420/controlling-webots-simulation-step)
- [Webots glossary – basicTimeStep](https://cyberbotics.com/doc/reference/glossary)

---

## 8. Known issues with ROS 2 Humble

| Issue | Severity | Workaround |
|-------|----------|------------|
| `webots_ros2` Humble apt packages lag a few weeks behind Webots releases | Low | Build from source or pin Webots version |
| `ros2_control` + `controller_manager` integration requires extra config; not plug-and-play vs Gazebo | Medium | Use `webots_ros2_control` hardware interface; see [GitHub issue](https://github.com/cyberbotics/webots_ros2/issues) for current status |
| Webots R2022b + early `webots_ros2` Humble packages: `libController` mismatch | Fixed (R2023b) | Use R2023b or newer; this was resolved by Dec 2022 |
| `--no-rendering` on some Linux kernels still requires Xvfb for Mesa software GL | Low | Always use `xvfb-run` on CI; harmless on desktops |
| GPS publishes `PointStamped` (not `NavSatFix`) if `gpsCoordinateSystem` is not `"WGS84"` | Medium | Set field explicitly in PROTO; easy to miss |

Sources:
- [webots\_ros2 GitHub issue #461](https://github.com/cyberbotics/webots_ros2/issues/461)
- [webots\_ros2 open issues](https://github.com/cyberbotics/webots_ros2/issues)

---

## 9. Quick-start checklist

```
[ ] sudo apt install webots                        # Cyberbotics APT repo
[ ] sudo apt install ros-humble-webots-ros2        # bridge + driver
[ ] sudo apt install xvfb                          # headless support
[ ] Create golf_cart.wbt with CitroenCZeroSimple,
    override wheelbase/track fields
[ ] Add Lidar, GPS (WGS84), InertialUnit, Gyro,
    Accelerometer to extensionSlot
[ ] Write golf_cart.urdf with <device> tags
    (reference names must match Webots device names)
[ ] Launch with WebotsLauncher(ros2_supervisor=True)
[ ] Set use_sim_time: true on all navigation nodes
[ ] Test: ros2 topic echo /scan (expect LaserScan)
[ ] Test: ros2 topic echo /gps/fix (expect NavSatFix)
[ ] Test: ros2 topic echo /imu/data (expect Imu)
```

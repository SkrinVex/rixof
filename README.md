<p align="center">
  <img src="docs/banner.png" alt="Rixof by SkrinVex" width="100%">
</p>

# Rixof

An open-source cross-platform port of [Rigs of Rods](https://www.rigsofrods.org/) built with a native C++ GDExtension physics core and Godot 4 frontend for **Android (ARM64)**, **Linux (x86_64)**, and **Windows (x86_64)**.

Rixof runs Rigs of Rods' soft-body node-and-beam vehicle simulation at 2000 Hz directly on mobile and desktop hardware while adding touch controls, a mobile HUD layout editor, on-device `.zip` mod importing, first-person cockpit interaction, an interactive X-Ray skeleton & telemetry debugger, and multiplayer.

---

## Screenshots

| Kurogane S86 & Rixof Proving Grounds | X-Ray Skeleton & Live Telemetry (`F4`) |
| :---: | :---: |
| ![Kurogane S86 on Rixof Proving Grounds](docs/screenshots/01_kurogane_s86_proving_grounds.jpg) | ![97 km/h wall impact with X-Ray skeleton and live telemetry](docs/screenshots/02_xray_skeleton_telemetry.jpg) |

| First-Person Cockpit, Rotating Wheel & Live Mirrors | Night Pop-Up Headlights |
| :---: | :---: |
| ![First-person driver cockpit with live side mirror](docs/screenshots/03_fpv_cockpit_mirrors.jpg) | ![Night mode with pop-up headlights](docs/screenshots/04_night_popup_headlights.jpg) |

| Rixof Proving Grounds (1024×1024m) | Interactive Doors, Hood & Hatch |
| :---: | :---: |
| ![Aerial overview of Rixof Proving Grounds](docs/screenshots/05_proving_grounds_aerial.jpg) | ![Opening doors, hood, hatch and pop-up headlights](docs/screenshots/06_interactive_panels_open.jpg) |

---

## Bundled Official Content (100% Commercial-Clean)

- **Vehicle — Kurogane S86 (`godot_project/assets/vehicles/kurogane_s86/`)**:
  - Three tuned configs: **GT (Street RWD)**, **Drift Spec (268 Nm RWD, high-angle steering)**, and **Rally AWD (+45 mm lifted long-travel suspension)**.
  - Progressive `shocks2` suspension, staged front/rear soft-body crumple zones, rigid passenger safety cell, real column-aligned rotating steering wheel, live 3D `videocamera` side mirrors, pop-up headlights, opening doors/hood/hatch, and 4A-GE engine audio.
  - Base 3D mesh by Martin Trafas (**CC-BY-4.0**), audio by qopsinonstudios (**CC0/CC-BY**), chassis & engineering by Rixof Team — see [CREDITS.md](CREDITS.md).
- **Map — Rixof Proving Grounds (`godot_project/assets/terrains/rixof_proving_grounds/`)**:
  - 100% original 1024×1024m crash-test and vehicle dynamics proving ground featuring Crash-Test Alley (full-width wall, 40% offset barrier, Euro NCAP steel pole, angled deflection barrier), 14°/24°/barrel-roll ramps, overpass bridge, progressive curbs, washboard & mogul suspension tracks, 8-surface traction test pads (`asphalt`, `concrete`, `gravel`, `sand`, `dirt`, `grass`, `ice`, `mud`), 90m skidpad drift circle, 600m runway, off-road grade hills, telemetry control tower, and a working fuel station.

---

## What's Inside

- **Soft-Body Physics (`source/android_port/core/`)**:
  - 2000 Hz node/beam simulation (`RoRActor`, `Collisions`, `DynamicCollisions`, `FlexBody`, `Engine`, `PointColDetector`) ported from upstream Rigs of Rods, plus an optional 120 Hz `LITE` mode for low-end devices.
  - Upstream ground surface table (`godot_project/assets/config/ground_models.cfg`) covering concrete, asphalt, gravel, rock, sand, dirt, grass, ice, snow, metal, and mud.
  - Pressure-dependent tire durability, thermal engine/radiator damage, fuel consumption, differentials/transfer cases, couplers, winches, and node-grabbing.
- **X-Ray Skeleton & Live Chassis Telemetry (`F4`)**:
  - Real-time see-through beam skeleton (color-coded by structure, stress, plastic deformation, suspension shocks, steering hydros, command actuators, and gold Center-of-Mass crosshair) plus skeleton-only view.
  - Live per-wheel normal load (N), steering angle, slip, tire pressure, active ground surface, shock compression (mm), mass, and F/R weight distribution.
- **RoR Mod Compatibility (`godot_project/scripts/ModImporter.gd`, `godot_project/assets/ror_shared/`)**:
  - Imports raw Rigs of Rods `.zip` vehicle/trailer/machine/prop archives on-device (no PC pre-conversion needed): converts Ogre `.mesh` binaries in C++, decodes DDS/PNG/JPG/TGA/BMP/WebP textures, parses `.material` and `.soundscript` files.
  - Ships 224 shared upstream RoR material definitions (`tracks/*`, `managed/*`, `RoR/*`, wheel faces/bands, flares, props), 124 shared textures, and 17 common prop meshes so community mods load cleanly without missing textures.
- **Walk Mode, First-Person Interaction & Controls**:
  - Real-geometry Walk Mode collision around vehicles and open doors; interactive 3D triggers in both Walk Mode and First-Person (`COCKPIT` / `DUMMY`) cameras.
  - Touch steering (buttons, virtual wheel, progressive pedals), screen edge dead-zone margin, drag-and-resize HUD layout editor, plus full keyboard/mouse and gamepad support.
  - Multi-vehicle spawning, vehicle configurator, crash-test dummies with head-cam, live 3D mirrors, photo mode, and WebSocket multiplayer.

---

## Repository Structure

```text
source/
  main/                  Upstream Rigs of Rods C++ reference source
  android_port/
    core/                Standalone C++ physics, Ogre mesh converter, collisions, flexbodies, dummies
    gdextension/         Godot 4 GDExtension bridge (RoRSimulationNode)
    tests/               Level A unit tests & Level B physics integration tests
resources/               Upstream RoR materials, textures, meshes, and config files
godot_project/
  assets/                Official Kurogane S86 vehicle, Rixof Proving Grounds map, shared RoR assets (ror_shared/), UI
  scenes/                Godot 4 scenes (Main.tscn, RixofProvingGrounds.tscn)
  scripts/               GDScript gameplay, ModImporter, HUD, audio, tire effects, multiplayer
  tests/                 Headless runtime integration test suite
scripts/                 Build and verification scripts
docs/                    Banner artwork & showcase screenshots
```

---

## Building from Source

### Prerequisites

- **CMake** >= 3.22 and **Ninja** (or Make)
- **C++17 compiler**: GCC/Clang (Linux), Android NDK r26+ (Android ARM64), MinGW-w64 `x86_64-w64-mingw32-g++` (Windows cross-compile)
- **Godot 4.7.2** (`godot4` on `PATH`)
- **`godot-cpp`** cloned at `external/godot-cpp` matching the Godot 4 version

### 1. Build Linux Host Library & Run C++ Physics Tests

```bash
cmake -S source/android_port -B build/linux-x86_64 -G Ninja \
  -DCMAKE_BUILD_TYPE=Debug \
  -DROR_BUILD_TESTS=ON
cmake --build build/linux-x86_64 -j$(nproc)
ctest --test-dir build/linux-x86_64 --output-on-failure
```

This compiles `godot_project/bin/libRoRGDExtension.linux.template_debug.x86_64.so` and runs both `LevelA_PhysicsUnitTests` and `LevelB_IntegrationTests`.

### 2. Run the Godot Headless Runtime Test Suite

```bash
cd godot_project
godot4 --headless --path . --script tests/test_godot_runtime.gd
```

### 3. Build Android (ARM64) Library

```bash
cmake -S source/android_port -B build/android-arm64-release -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}/ndk/26.1.10909125/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI=arm64-v8a \
  -DANDROID_PLATFORM=android-24 \
  -DCMAKE_BUILD_TYPE=Release \
  -DROR_BUILD_TESTS=OFF
cmake --build build/android-arm64-release -j$(nproc)
```

Outputs `godot_project/bin/libRoRGDExtension.android.template_release.arm64.so`.

### 4. Cross-Compile Windows (x86_64) Library from Linux

```bash
cmake -S source/android_port -B build/windows-x86_64-release -G Ninja \
  -DCMAKE_SYSTEM_NAME=Windows \
  -DCMAKE_C_COMPILER=x86_64-w64-mingw32-gcc \
  -DCMAKE_CXX_COMPILER=x86_64-w64-mingw32-g++ \
  -DCMAKE_BUILD_TYPE=Release \
  -DROR_BUILD_TESTS=OFF
cmake --build build/windows-x86_64-release -j$(nproc)
```

Outputs `godot_project/bin/libRoRGDExtension.windows.template_release.x86_64.dll`.

---

## License & Attribution

- Engine & physics code: **GNU General Public License v3.0** — see [COPYING](COPYING).
- Official content & Creative Commons credits: see [CREDITS.md](CREDITS.md).

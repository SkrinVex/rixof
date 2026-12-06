# Rixof

An open-source cross-platform port of [Rigs of Rods](https://www.rigsofrods.org/) built with a native C++ GDExtension physics core and Godot 4 frontend for **Android (ARM64)**, **Linux (x86_64)**, and **Windows (x86_64)**.

Rixof runs Rigs of Rods' soft-body node-and-beam vehicle simulation at 2000 Hz directly on mobile and desktop hardware while adding touch controls, a mobile HUD layout editor, on-device `.zip` mod importing, first-person cockpit interaction, and multiplayer.

---

## Screenshots

| Mobile Touch HUD | Soft-Body Deformation |
| :---: | :---: |
| ![Mobile driving HUD](docs/screenshots/01_mobile_hud_driving.jpg) | ![Soft-body barrier crash](docs/screenshots/03_softbody_crash_deformation.jpg) |

| First-Person Cockpit & Doors | Night Optical Headlights |
| :---: | :---: |
| ![First-person cockpit view](docs/screenshots/02_fpv_interactive_door.jpg) | ![Night headlights emission](docs/screenshots/04_night_headlights_emission.jpg) |

| Heavy Trucks & Trailers |
| :---: |
| ![Scania R560 heavy truck](docs/screenshots/05_scania_heavy_truck.jpg) |

---

## What's Inside

- **Soft-Body Physics (`source/android_port/core/`)**:
  - 2000 Hz node/beam simulation (`RoRActor`, `Collisions`, `DynamicCollisions`, `FlexBody`, `Engine`, `PointColDetector`) ported from upstream Rigs of Rods, plus an optional 120 Hz `LITE` mode for low-end devices.
  - Upstream ground surface table (`godot_project/assets/config/ground_models.cfg`) covering concrete, asphalt, gravel, rock, sand, dirt, grass, ice, snow, metal, and mud.
  - Pressure-dependent tire durability, thermal engine/radiator damage, fuel consumption, differentials/transfer cases, couplers, winches, and node-grabbing.
- **RoR Mod Compatibility (`godot_project/scripts/ModImporter.gd`, `godot_project/assets/ror_shared/`)**:
  - Imports raw Rigs of Rods `.zip` vehicle/trailer/machine/prop archives on-device (no PC pre-conversion needed): converts Ogre `.mesh` binaries in C++, decodes DDS/PNG/JPG/TGA/BMP/WebP textures, parses `.material` and `.soundscript` files.
  - Ships 224 shared upstream RoR material definitions (`tracks/*`, `managed/*`, `RoR/*`, wheel faces/bands, flares, props), 124 shared textures, and 17 common prop meshes (`dashboard.mesh`, `dirwheel.mesh`, `seat.mesh`, `beacon.mesh`, mirrors, etc.) so community mods that rely on base RoR assets load cleanly without missing textures.
  - Geometry-based PBR emission lighting for `anim_texture` and `materialflarebindings` headlights, brake lights, and turn signals.
- **Walk Mode & First-Person Interaction**:
  - Exit any vehicle to walk around it with real-geometry collision (no inflated bounding box blocking open doors or rotated corners).
  - Interactive 3D door, hood, and tailgate triggers work in both Walk Mode and First-Person (`COCKPIT` / `DUMMY`) cameras.
- **Controls & Mobile UI**:
  - Touch steering (buttons, virtual wheel, progressive pedals), screen edge dead-zone margin, and a full drag-and-resize HUD layout editor.
  - Full keyboard/mouse and gamepad support on desktop and Android.
- **Extra Systems**:
  - Multi-vehicle spawning, vehicle configurator (configs, paint, part stripping, tuning), crash-test dummies with head-cam, live 3D side/rearview mirrors (`videocamera`), photo mode, and WebSocket multiplayer.

---

## Repository Structure

```text
source/
  main/                  Upstream Rigs of Rods C++ reference source
  android_port/
    core/                Standalone C++ physics, Ogre mesh converter, collisions, flexbodies, dummies
    gdextension/         Godot 4 GDExtension bridge (RoRSimulationNode)
    tests/               Level A unit tests & Level B multi-vehicle physics integration tests
resources/               Upstream RoR materials, textures, meshes, and config files
godot_project/
  assets/                Bundled vehicles, terrains, shared RoR assets (ror_shared/), configs, UI
  scenes/                Godot 4 main scene
  scripts/               GDScript gameplay, ModImporter, HUD, audio, tire effects, multiplayer
  tests/                 Headless runtime integration test suite & 3D preview renderer
scripts/                 Build, asset packing, and verification helper scripts
docs/screenshots/        Showcase captures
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

Outputs `godot_project/bin/rixof_physics.dll`.

### 5. Rebuilding Shared RoR Assets (Optional)

If upstream files in `resources/` are updated, regenerate `godot_project/assets/ror_shared/`:

```bash
cd godot_project
godot4 --headless --path . --script ../scripts/build_ror_shared_assets.gd
```

---

## Exporting Releases

`godot_project/export_presets.cfg` intentionally contains **no signing keys, keystore paths, or passwords**. When exporting signed Android APKs locally, supply your own keystore via Godot's Export dialog or environment-backed local config outside the repository.

---

## Upstream Attribution & License

Rixof is a derivative work based on **Rigs of Rods**.

- Original Rigs of Rods authors:
  - Copyright (c) 2005-2013 Pierre-Michel Ricordel
  - Copyright (c) 2007-2013 Thomas Fischer
  - Copyright (c) 2009-2025 Petr Ohlidal and Rigs of Rods contributors
- Licensed under the **GNU General Public License v3.0 or later (GPLv3+)**. See [COPYING](COPYING) and [DEPENDENCIES.md](DEPENDENCIES.md) for details.
- Community vehicle and terrain mods are separate works governed by their respective authors' licenses.

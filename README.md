<p align="center">
  <img src="docs/banner.png" alt="Rixof" width="100%">
</p>

# Rixof

Soft-body vehicle simulator powered by the [Rigs of Rods](https://www.rigsofrods.org/) C++ physics engine (2000 Hz node-and-beam simulation) wrapped as a Godot 4 GDExtension for **Android (ARM64)**, **Linux**, and **Windows**.

## Screenshots

| | |
| :---: | :---: |
| ![Kurogane S86 on Rixof Proving Grounds](docs/screenshots/01_kurogane_s86_proving_grounds.jpg) | ![X-Ray skeleton and live telemetry](docs/screenshots/02_xray_skeleton_telemetry.jpg) |
| ![First-person cockpit and live mirrors](docs/screenshots/03_fpv_cockpit_mirrors.jpg) | ![Night mode with pop-up headlights](docs/screenshots/04_night_popup_headlights.jpg) |
| ![Rixof Proving Grounds overview](docs/screenshots/05_proving_grounds_aerial.jpg) | ![Interactive doors, hood, hatch and headlights](docs/screenshots/06_interactive_panels_open.jpg) |

## Features

- **2000 Hz Soft-Body Physics** — node-and-beam chassis deformation, plastic bending, breakable parts, suspension shocks, differentials, tire pressure/damage, engine thermals, fuel consumption, couplers, winches, and node-grabbing, plus an optional 120 Hz `LITE` mode for lower-end devices.
- **RoR Mod Support** — imports Rigs of Rods `.zip` vehicle/trailer/prop archives directly in-game (Ogre `.mesh` parsing in C++, DDS/PNG/JPG/TGA/WebP textures, `.material` and `.soundscript` support, plus shared upstream RoR materials and prop meshes).
- **Weather** — rain, snow, fog, clouds, wind and thunderstorms with their own window and sliders; wet roads, puddles and black ice that change the grip, drops, mud and snow on the windscreen, wipers that clean exactly what they reach, a washer, and rain that slowly washes the mud off.
- **X-Ray & Telemetry (`F4`)** — live beam skeleton overlay (structure, stress, deformation, shocks, hydros, actuators, center of mass) and per-wheel telemetry (load, slip, pressure, surface, suspension travel).
- **Walk Mode & First-Person Interaction** — walk around vehicles, open doors/hood/trunk from outside or inside the cabin, crash-test dummies with head-cam, live 3D side mirrors, photo mode, and multiplayer.
- **Mobile & Desktop Controls** — customizable touch HUD layout editor, steering buttons / virtual wheel / analog pedals, keyboard/mouse, and gamepad support.

## Included Content

- **Kurogane S86** (`godot_project/assets/vehicles/kurogane_s86/`) — lightweight rear/all-wheel-drive coupe in three configs (**GT**, **Drift**, **Rally AWD**) with opening panels, pop-up headlights, rotating steering wheel, and live mirrors.
- **Kurogane K-250** (`godot_project/assets/vehicles/kurogane_k250/`) — body-on-frame 4x4 pickup in three configs. Its body model is licensed for use in official builds only, so the public repository contains the physics configs and sounds but not the meshes and textures; builds made from this repository simply don't list the K-250.
- **Rixof Proving Grounds** (`godot_project/assets/terrains/rixof_proving_grounds/`, `godot_project/scenes/RixofProvingGrounds.tscn`) — 1024×1024m test map with crash barriers, Euro NCAP pole, ramps, bridge, suspension tracks, 8 surface traction pads, skidpad, runway, hills, and fuel station.
- **Caldera Island** (`godot_project/assets/terrains/caldera_island/`) — 2048×2048m volcanic island: a 4.4 km coast road with a tunnel, a lava bridge and an arch bridge over a fjord, a six-hairpin pass road to a frozen crater lake, a gravel rally descent, a 300 m jump over the road, a harbour town with a drive-on ferry, an airfield, a mud basin and forest tracks. Comes with six missions of its own. The map files are part of official builds only; builds made from this repository simply don't list it.

## Modding

- [Extensions of the `.truck` format](docs/TRUCK_EXTENSIONS.md) ([по-русски](docs/TRUCK_EXTENSIONS.ru.md)): cabin light, parking sensors, traction control limit, windscreen wipers and washer, glowing brake discs, body zones, exchangeable parts
- [People in vehicles](docs/OCCUPANTS.md) ([по-русски](docs/OCCUPANTS.ru.md)): seats, driver, steering wheel, levers, pedals, character skins
- [Snowmen on a map](docs/SNOWMEN.md) ([по-русски](docs/SNOWMEN.ru.md))
- [Missions](docs/MISSIONS.md): AngelScript missions

## Project Structure

```text
source/
  main/                  Upstream Rigs of Rods C++ source
  android_port/
    core/                Standalone C++ physics, mesh loader, collisions, flexbodies
    gdextension/         Godot 4 GDExtension (RoRSimulationNode)
    tests/               C++ unit and integration tests
resources/               Shared RoR materials, textures, meshes, and configs
godot_project/
  assets/                Vehicles, terrains, shared RoR assets, UI
  scenes/                Main.tscn, RixofProvingGrounds.tscn
  scripts/               Gameplay, HUD, audio, mod importer, multiplayer
  tests/                 Godot headless integration tests
scripts/                 Build and APK verification scripts
```

## Building from Source

### Requirements

- CMake >= 3.22 and Ninja
- C++17 toolchain: GCC/Clang (Linux), Android NDK r26+ (Android ARM64), MinGW-w64 (Windows cross-compile)
- Godot 4.7.2 (`godot4`) and matching `godot-cpp` checked out in `external/godot-cpp`

### Linux (Host Library & Tests)

```bash
cmake -S source/android_port -B build/linux-x86_64 -G Ninja \
  -DCMAKE_BUILD_TYPE=Debug \
  -DROR_BUILD_TESTS=ON
cmake --build build/linux-x86_64 -j$(nproc)
ctest --test-dir build/linux-x86_64 --output-on-failure
```

Open `godot_project/project.godot` in Godot 4 Editor to run or edit scenes, or run the headless suite:

```bash
cd godot_project
godot4 --headless --path . --script tests/test_godot_runtime.gd
```

### Android (ARM64)

```bash
cmake -S source/android_port -B build/android-arm64-release -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}/ndk/26.1.10909125/build/cmake/android.toolchain.cmake" \
  -DANDROID_ABI=arm64-v8a \
  -DANDROID_PLATFORM=android-24 \
  -DCMAKE_BUILD_TYPE=Release \
  -DROR_BUILD_TESTS=OFF
cmake --build build/android-arm64-release -j$(nproc)
```

### Windows (x86_64 Cross-Compile)

```bash
cmake -S source/android_port -B build/windows-x86_64-release -G Ninja \
  -DCMAKE_SYSTEM_NAME=Windows \
  -DCMAKE_C_COMPILER=x86_64-w64-mingw32-gcc \
  -DCMAKE_CXX_COMPILER=x86_64-w64-mingw32-g++ \
  -DCMAKE_BUILD_TYPE=Release \
  -DROR_BUILD_TESTS=OFF
cmake --build build/windows-x86_64-release -j$(nproc)
```

## License

- Source code: **GPL-3.0** — see [COPYING](COPYING).
- Asset licenses and third-party credits: see [CREDITS.md](CREDITS.md).

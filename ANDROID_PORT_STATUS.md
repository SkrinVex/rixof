# Rigs of Rods — Experimental Android Port Status (Godot 4 + C++ GDExtension)

## 1. Architecture Overview

The Android port preserves the authentic **Rigs of Rods C++17 soft-body node-beam physics engine** (`ror_core`) and exposes it to **Godot 4.7.2** through a native C++ GDExtension (`RoRGDExtension`, class `RoRSimulationNode`). Godot's built-in RigidBody physics is **not** used.

- **Native C++ Physics Core (`source/android_port/core/`)**:
  - `RoRActor.{h,cpp}`: Parses genuine `.truck` vehicle definitions (`globals`, `engine`, `engoption`, `torquecurve`, `brakes`, `nodes`/`nodes2`, `beams`, `shocks`/`shocks2`/`shocks3`, `hydros`, `commands`/`commands2`, `wheels`, `axles`, `cameras`, `cinecam`, `contacters`, `fixes`, `submesh` + `texcoords` + `cab` + `backmesh`) and executes the fixed `2000 Hz` (`PHYSICS_DT = 0.0005s`) soft-body simulation (`StepPhysics`, `CalcNodes`, `CalcDifferentials`, `CalcWheels`, `CalcShocks`/`CalcShocks2`/`CalcShocks3`, `CalcHydros`, `CalcBeams`, `CalcCabCollisions`).
  - `Engine.{h,cpp}`, `TorqueCurve.{h,cpp}`, `Differentials.{h,cpp}`, `CmdKeyInertia.{h,cpp}`: Engine RPM integration, turbo lag/wastegate/BOV, spline torque curves, automatic/manual gearbox + clutch model, open/locked/viscous/split differentials, and steering hydro inertia.
  - `Collisions.{h,cpp}`, `PointColDetector.{h,cpp}`, `Triangle.h`, `CartesianToTriangleTransform.h`, `DynamicCollisions.{h,cpp}`: Stribeck ground contact physics (`primitiveCollision`), spatial-hashed `collision_box_t` obstacles, k-d tree intra-actor cab self-collision.
  - `RoRWorld.{h,cpp}`: Proving ground terrain heightfield (`ProvingGroundTerrain`: flat central asphalt pad, washboard suspension strip, jump ramp, concrete crash barrier + slalom blocks), frame accumulator stepping (`StepFrame` / `StepExactSubsteps`), and live soft-body geometry extraction (`BuildDeformableBodyTriangles`, `BuildDeformableWheelTriangles`, `BuildBeamSkeletonLines`).
  - `OgreMathCompat.h`, `SimConstants.h`, `ApproxMath.h`, `SimData.h`, `BitFlags.h`: Standalone `Ogre::Vector3`/`Quaternion`/`Matrix3`/`SimpleSpline`/`StringUtil` drop-in layer with zero Ogre3D/GLES runtime dependency.
- **Godot 4 GDExtension Wrapper (`source/android_port/gdextension/`)**:
  - `RoRSimulationNode.{h,cpp}`, `register_types.cpp`: Entry point `ror_gdextension_library_init`, binds `RoRSimulationNode` into `ClassDB` and pushes live deformed triangles (`MeshInstance3D` `ArrayMesh`) and stress-colored beam line overlays every frame without modifying Godot PhysicsServer.
- **Godot 4.7.2 Mobile Frontend (`godot_project/`)**:
  - `scenes/Main.tscn`, `scripts/Main.gd`, `ror_gdextension.gdextension`, `project.godot`, `export_presets.cfg`.
  - Flat dark minimalist UI (`PLAY`, `SETTINGS`, `EXIT`, `PAUSE` overlay, live telemetry bar with physics step timing in ms), vehicle selector (`DAF Semi Truck`, `RVI Agora S Bus`, `RoR 4x4 Offroad Buggy`), steering sensitivity, `AUTO`/`MANUAL` gearbox toggle, `All + Stress` / `Shocks & Hydros` / `Hidden` skeleton overlay toggle, 4 camera modes with touch-drag orbit, and multi-touch driving pads.

## 2. Ported vs Adapted vs Isolated Subsystems

| Subsystem | Status | Implementation Notes |
|---|---|---|
| Node-beam integration (`PHYSICS_DT = 0.0005s`) | Preserved | Authentic Euler position/velocity integration, `RecalculateNodeMasses()`, aerodynamic drag |
| Elastic + plastic beam deformation & breaking | Preserved | Compressive/tensile yield (`maxposstress`/`maxnegstress`), `plastic_coef`, breaking & `detacher_group` |
| Soft-body cylindrical wheels & suspension | Preserved | Radial tire node rings + `SHOCK1`/`SHOCK2`/`SHOCK3` + `hydros` steering + ABS/TC support |
| Powertrain (`Engine`, `TorqueCurve`, `Differentials`) | Preserved | Ported without UI/sound macros; full `AUTO` and `MANUAL` shifting |
| Ground & obstacle collision (`Collisions`) | Preserved | `primitiveCollision` static adhesion + Stribeck dynamic sliding friction; heightfield + `collision_box_t` |
| Intra-actor mesh collision (`PointColDetector`) | Preserved | Barycentric cab triangle self-collision on deformed body panels |
| Rendering / Windowing / Input / APK | Replaced by Godot 4.7.2 | Replaced desktop Ogre3D/MyGUI/OIS/OpenAL with Godot Mobile renderer + `ArrayMesh` + Control touch pads |
| Audio (`OpenAL`), AngelScript, Multiplayer, FlexBody `.mesh` | Isolated / Omitted | Excluded from initial stage; cab panels use `.truck` `submesh`/`cab` triangles directly |

## 3. Vehicles & Assets (`godot_project/assets/`)

All included assets are licensed under **GPLv3** (see `godot_project/assets/LICENSE_CONTENT.txt`):
- `vehicles/b6b0UID-semi.truck` — **DAF Semi Truck** (official `RigsOfRods/content`: 176 nodes, 743 beams, 4 wheels, 126 cab submesh tris, 11,156 kg)
- `vehicles/95bbUID-agoras.truck` — **RVI Agora S Bus** (official `RigsOfRods/content`: 195 nodes, 862 beams, 4 wheels, 152 cab submesh tris, 13,158 kg)
- `vehicles/ror_offroad.truck` — **RoR 4x4 Offroad Buggy** (lightweight 4WD proving-ground vehicle: 100 nodes, 410 beams, 4 wheels, 44 cab submesh tris, 2,509.8 kg)
- `config/simple2_groundmodel.cfg`, `config/torque_models.cfg`, `config/inertia_models.cfg`, `terrains/simple2.terrn2`

## 4. Verification Summary

- **Level A (`LevelA_PhysicsUnitTests`, `ctest`)**: `6/6` passed (`test_hookes_law_and_damping`, `test_fixed_dt_stability`, `test_beam_plastic_deformation_and_breaking`, `test_ground_collision_and_stribeck_friction`, `test_shocks_and_hydros`, `test_engine_and_differentials`).
- **Level B (`LevelB_IntegrationTests`, `ctest`)**: Passed full settle -> throttle -> steer -> brake -> reverse -> deformable mesh extraction across `ror_offroad.truck` (`78.95 km/h`), `b6b0UID-semi.truck` (`25.0 km/h`), and `95bbUID-agoras.truck` (`21.4 km/h`), plus concrete barrier crash deformation (`deformedBeams=10`).
- **Level C (`scripts/verify_android_apk.sh`)**: Verified `build/ror-android-debug.apk` (42 MB) via `apksigner` (APK Signature Scheme v2 & v3), `aapt2 dump badging` / `xmltree` (`org.rigsofrods.android`, `arm64-v8a`, `sdkVersion 24`, `targetSdkVersion 36`, GLES 3.0, landscape `screenOrientation=0`, `GodotAppLauncher`), and `llvm-readelf` / `llvm-nm` on extracted `lib/arm64-v8a/libRoRGDExtension.android.template_debug.arm64.so` (`ELF64 AArch64`, exporting `ror_gdextension_library_init`).
- **Level D (Godot 4.7.2 Headless Runtime `res://tests/test_godot_runtime.gd`)**: Loaded `Main.tscn`, verified `RoRSimulationNode` GDExtension class binding, UI navigation, all 3 vehicles driving & resetting smoothly (~`0.29–0.57 ms` physics step per 60 Hz frame), and pause/gearbox/camera/overlay controls.
- **Hardware / Emulator Limitation**: `/dev/kvm` is unavailable on this nested KVM host environment, preventing hardware-accelerated Android OS emulator booting on the server. Runtime validation covers Level D headless Godot execution + Level C Android `arm64-v8a` APK/ELF/symbol/asset verification.

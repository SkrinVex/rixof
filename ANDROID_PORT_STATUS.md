# Rigs of Rods — Experimental Android Port Status (Godot 4 + C++ GDExtension)

## 1. Architecture Overview

The Android port preserves the authentic **Rigs of Rods C++17 soft-body node-beam physics engine** (`ror_core`) and exposes it to **Godot 4.7.2** through a native C++ GDExtension (`RoRGDExtension`, class `RoRSimulationNode`). Godot's built-in RigidBody physics is **not** used.

- **Native C++ Physics Core (`source/android_port/core/`)**:
  - `RoRActor.{h,cpp}`: Parses genuine `.truck` vehicle definitions (`globals`, `enable_advanced_deformation`, `minimass`, `engine`, `engoption`, `torquecurve`, `brakes`, `managedmaterials`, `nodes`/`nodes2`, `set_node_defaults`, `beams`, `set_beam_defaults`/`set_beam_defaults_scale`, `shocks`/`shocks2`/`shocks3`, `hydros`, `commands`/`commands2`, `wheels`/`wheels2`/`meshwheels`/`meshwheels2`/`flexbodywheels`, `axles`, `cameras`, `cinecam`, `contacters`, `fixes`, `submesh` + `texcoords` + `cab` + `backmesh`, `flexbodies` + `forset`, `props`) and executes the fixed `2000 Hz` (`PHYSICS_DT = 0.0005s`) soft-body simulation (`StepPhysics`, `CalcNodes`, `CalcDifferentials`, `CalcWheels`, `CalcShocks`/`CalcShocks2`/`CalcShocks3`, `CalcHydros`, `CalcBeams`, `CalcCabCollisions`, `UpdateFlexBodies`).
  - `FlexBody.{h,cpp}`: Authentic CPU 3-node vertex-locator `FlexBodyInstance` soft-body mesh deformation, `ComputeNodeFrameTransform()` (exact Z*Y*X Euler rotation order), per-vertex sticky damage alphas driven by plastic deformation / broken beams / hard obstacle impacts, and `FlexWheelVisual` (`FlexMeshWheel` soft-body tire cylinder + spinning rim transform).
  - `Engine.{h,cpp}`, `TorqueCurve.{h,cpp}`, `Differentials.{h,cpp}`, `CmdKeyInertia.{h,cpp}`: Engine RPM integration, turbo lag/wastegate/BOV, spline torque curves, automatic/manual gearbox + clutch model, open/locked/viscous/split differentials, and steering hydro inertia.
  - `Collisions.{h,cpp}`, `PointColDetector.{h,cpp}`, `Triangle.h`, `CartesianToTriangleTransform.h`, `DynamicCollisions.{h,cpp}`: Stribeck ground contact physics (`primitiveCollision`), spatial-hashed `collision_box_t` obstacles (evaluated independently of ground contact), k-d tree intra-actor cab self-collision.
  - `RoRWorld.{h,cpp}`: Proving ground terrain heightfield (`ProvingGroundTerrain`: flat central asphalt pad, washboard suspension strip, jump ramp, concrete crash barrier at `-36 m`, offset crash pillar, and slalom blocks), auto-grounding spawn alignment, frame accumulator stepping (`StepFrame` / `StepExactSubsteps`), and live soft-body geometry extraction.
  - `OgreMathCompat.h`, `SimConstants.h`, `ApproxMath.h`, `SimData.h`, `BitFlags.h`: Standalone `Ogre::Vector2`/`Vector3`/`Quaternion`/`Matrix3`/`SimpleSpline`/`StringUtil` drop-in layer with zero Ogre3D/GLES runtime dependency.
- **Godot 4 GDExtension Wrapper (`source/android_port/gdextension/`)**:
  - `RoRSimulationNode.{h,cpp}`, `register_types.cpp`: Entry point `ror_gdextension_library_init`, binds `RoRSimulationNode` into `ClassDB` and pushes live deformed `FlexBody` / `MeshWheels2` / `Props` / `cab` `ArrayMesh` surfaces and optional stress-colored beam overlays every frame.
- **Godot 4.7.2 Mobile Frontend (`godot_project/`)**:
  - `scenes/Main.tscn`, `scripts/Main.gd`, `ror_gdextension.gdextension`, `project.godot`, `export_presets.cfg`, custom adaptive launcher icons (`icon.png`, `icons/{launcher_192,adaptive_fg_432,adaptive_bg_432}.png`).
  - Flat dark minimalist UI with dynamic Android cutout / safe-area margins (`DisplayServer.get_display_safe_area()`), `DEVICE_ID_EMULATION` touch guard, custom PBR + damage-blending `ShaderMaterial`s for `flexmesh_standard` and `flexmesh_transparent` glass, 4 vehicles (default: `1988 Honda Accord Hatchback`), 4 camera modes with touch-drag orbit, and multi-touch driving pads.

## 2. Ported vs Adapted vs Isolated Subsystems

| Subsystem | Status | Implementation Notes |
|---|---|---|
| Node-beam integration (`PHYSICS_DT = 0.0005s`) | Preserved | Authentic Euler position/velocity integration, `RecalculateNodeMasses()`, aerodynamic drag |
| Elastic + plastic beam deformation & breaking | Preserved | Compressive/tensile yield (`maxposstress`/`maxnegstress`), `enable_advanced_deformation`, `plastic_coef`, breaking & `detacher_group` |
| `FlexBody` & `MeshWheels2` & `Props` | Preserved | 3-node Euclidean vertex-locator deformation, damage texture alpha blending, soft-body tire mesh + spinning rim, steering wheel prop |
| Soft-body cylindrical wheels & suspension | Preserved | Radial tire node rings + `SHOCK1`/`SHOCK2`/`SHOCK3` + `hydros` steering + `commands2` latches + ABS/TC support |
| Powertrain (`Engine`, `TorqueCurve`, `Differentials`) | Preserved | Ported without UI/sound macros; full `AUTO` and `MANUAL` shifting |
| Ground & obstacle collision (`Collisions`) | Preserved | `primitiveCollision` static adhesion + Stribeck dynamic sliding friction; heightfield + `collision_box_t` |
| Intra-actor mesh collision (`PointColDetector`) | Preserved | Barycentric cab triangle self-collision on deformed body panels |
| Rendering / Windowing / Input / APK | Replaced by Godot 4.7.2 | Godot Mobile renderer + `ArrayMesh` + custom damage `ShaderMaterial` + Control touch pads with safe-area padding |
| Audio (`OpenAL`), AngelScript, Multiplayer | Isolated / Omitted | Excluded from current milestone |

## 3. Vehicles & Assets (`godot_project/assets/`)

- `vehicles/accord/` — **1988 Honda Accord Hatchback** (user-supplied local test vehicle by Gabester from `accord23.zip`, converted via `scripts/convert_accord.py` to 17 `.rormesh` files + 10 `.png` textures; **not GPLv3 redistributed** — see `vehicles/accord/readme.txt`): `396` nodes, `2255` beams, `4` `meshwheels2` wheels, `13` `FlexBody` panels, `7` props, `1178.4 kg`.
- Official **GPLv3** assets (see `godot_project/assets/LICENSE_CONTENT.txt`):
  - `vehicles/b6b0UID-semi.truck` — **DAF Semi Truck** (`176` nodes, `743` beams, `4` wheels, `126` cab submesh tris, `11,156 kg`)
  - `vehicles/95bbUID-agoras.truck` — **RVI Agora S Bus** (`195` nodes, `862` beams, `4` wheels, `152` cab submesh tris, `13,158 kg`)
  - `vehicles/ror_offroad.truck` — **RoR 4x4 Offroad Buggy** (`100` nodes, `410` beams, `4` wheels, `44` cab submesh tris, `2,509.8 kg`)
  - `config/simple2_groundmodel.cfg`, `config/torque_models.cfg`, `config/inertia_models.cfg`, `terrains/simple2.terrn2`

## 4. Verification Summary

- **Level A (`LevelA_PhysicsUnitTests`, `ctest`)**: `6/6` passed (`0.02 s`).
- **Level B (`LevelB_IntegrationTests`, `ctest`)**: Passed (`1.98 s`) across all 4 vehicles including `accord.truck` driving cycle and high-speed barrier crash deformation (`deformedBeams > 290`, `brokenBeams > 30`).
- **Visual 3D Render Verification (`godot_project/tests/render_verify_accord.gd` via `xvfb-run` + OpenGL 4.5 Mesa `llvmpipe`)**: Rendered and inspected 1280x720 screenshots confirming clean Honda Accord `FlexBody` panels, flush closed doors (`commands2`), tinted glass with visible interior & steering wheel, HUD safe-area margins, and dramatic frontal crash crumpling (`D:300 X:33`: V-buckled hood, crumpled front fenders/bumper, localized `accord_dmg.png` scratches, cracked lower windshield).
- **Level C (`scripts/verify_android_apk.sh`)**: Verified `build/ror-android-debug.apk` (`47 MB`) via `apksigner` (APK Signature Scheme v2 & v3), `aapt2 dump badging` / `xmltree` (`org.rigsofrods.android`, `arm64-v8a`, GLES 3.0, adaptive mipmap icons), packaged Accord `.rormesh`/`.png` assets, and `llvm-readelf`/`llvm-nm` on `lib/arm64-v8a/libRoRGDExtension.android.template_debug.arm64.so` (`AArch64`, exporting `ror_gdextension_library_init`).
- **Level D (Godot 4.7.2 Headless Runtime `res://tests/test_godot_runtime.gd`)**: Passed all checks across all 4 vehicles (`Honda Accord` FlexBody/tires/rims/props + barrier crash `297` deformed / `32` broken beams at `1.264 ms` physics step per 60 Hz frame, plus `DAF Semi`, `RVI Agora S`, and `RoR 4x4 Buggy`), HUD safe-area margins, and UI controls.
- **Hardware / Emulator Limitation**: `/dev/kvm` is unavailable on this host environment, preventing hardware-accelerated Android emulator booting; runtime validation combines OpenGL3 visual rendering, Level D headless Godot execution, and Level C Android `arm64-v8a` APK/ELF/symbol/asset verification.

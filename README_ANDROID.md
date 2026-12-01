# Rigs of Rods Mobile — Android Port (Godot 4 + C++ GDExtension)

Experimental native Android (`arm64-v8a`) port of **Rigs of Rods** running the original C++17 soft-body node-beam physics engine (`PHYSICS_DT = 0.0005s` / 2000 Hz) with authentic CPU `FlexBody` mesh deformation, `MeshWheels2`, and damage texture blending inside a **Godot 4.7.2** GDExtension.

## Repository Layout

- `source/android_port/core/` — Platform-independent RoR C++17 node-beam physics, `FlexBody`/`FlexWheelVisual`, engine/torque/differential/collision systems, proving ground terrain, and math compatibility layer (`OgreMathCompat.h`).
- `source/android_port/gdextension/` — Godot 4 C++ GDExtension (`RoRSimulationNode`, entry symbol `ror_gdextension_library_init`).
- `source/android_port/tests/` — Level A (`test_unit_physics.cpp`) and Level B (`test_integration_ror.cpp`) C++ automated tests.
- `godot_project/` — Godot 4.7.2 project (`Main.tscn`, `Main.gd`, `export_presets.cfg`, adaptive launcher icons in `icon.png` / `icons/`, vehicles & configs in `assets/`, `tests/test_godot_runtime.gd`, `tests/render_verify_accord.gd`).
- `scripts/convert_accord.py` — Offline Ogre v1.30 `.mesh` -> `.rormesh` and `.dds` -> `.png` asset converter.
- `scripts/build_android_port.sh` — Reproducible CLI build pipeline (Linux host tests + Godot headless test + Android NDK `arm64-v8a` Debug/Release build + Android APK export).
- `scripts/verify_android_apk.sh` — Level C APK signature, manifest, `arm64-v8a` ELF header/symbol, and packaged asset verification script.
- `ANDROID_PORT_STATUS.md` — Architecture breakdown, ported subsystems, and test results.

## Prerequisites (Local CLI Toolchain)

- CMake (`>= 3.17`, verified with SDK CMake `3.22.1`) & Ninja
- `godot-cpp` checked out in `external/godot-cpp` with `extension_api.json` dumped from Godot `4.7.2.stable`
- Android SDK (`platforms;android-34`, `build-tools;34.0.0`), Android NDK `26.1.10909125`, Java 17 (`keytool`), and Godot `4.7.2.stable` + Android export templates

## Build & Verify via CLI

Run the full build, host tests, Godot headless runtime check, Android `arm64-v8a` cross-compile, and signed APK export:

```bash
./scripts/build_android_port.sh
```

Verify the exported `build/ror-android-debug.apk`:

```bash
./scripts/verify_android_apk.sh build/ror-android-debug.apk
```

Run C++ Level A/B tests, Godot Level D test, and OpenGL3 visual render verification independently:

```bash
ctest --test-dir build/linux-x86_64 --output-on-failure
godot4 --headless --path godot_project --script res://tests/test_godot_runtime.gd
xvfb-run -a -s "-screen 0 1280x720x24" godot4 --rendering-driver opengl3 --windowed --resolution 1280x720 --path godot_project --script res://tests/render_verify_accord.gd
```

Install onto a physical ARM64 Android device via ADB:

```bash
adb install -r build/ror-android-debug.apk
```

## Telegram Build Delivery (APK + Windows ZIP)

To send the latest encrypted release builds (`build/rixof-release.apk` and `build/Rixof-Windows-x86_64.zip`) directly to `@SkrinVex` via the local Telegram Bot API Server (up to 2 GB per file):

```bash
python3 scripts/send_builds_tg.py all --caption "Release summary"
```

Full setup, security rules (`@SkrinVex`-only lock), and troubleshooting are documented in `doc/TELEGRAM_DELIVERY.md`.

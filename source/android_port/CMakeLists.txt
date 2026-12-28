cmake_minimum_required(VERSION 3.17)
project(RoRAndroidPort LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

option(ROR_BUILD_GDEXTENSION "Build Godot 4 GDExtension shared library" ON)
option(ROR_BUILD_TESTS "Build Level A and Level B C++ test binaries" ON)
set(ROR_GODOT_CPP_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../external/godot-cpp" CACHE PATH "Path to godot-cpp")
set(ROR_GODOT_OUT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../godot_project/bin" CACHE PATH "Output directory for GDExtension library")

# ----------------------------------------------------------------------------
# 0. AngelScript SDK (vendored 2.38.0) + RoR add-ons, for terrain/vehicle scripts
# ----------------------------------------------------------------------------
set(ROR_AS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../external/angelscript")
file(GLOB ROR_AS_SOURCES "${ROR_AS_DIR}/source/*.cpp")
if(ANDROID AND CMAKE_ANDROID_ARCH_ABI STREQUAL "arm64-v8a")
    enable_language(ASM)
    list(APPEND ROR_AS_SOURCES "${ROR_AS_DIR}/source/as_callfunc_arm64_gcc.S")
elseif(ANDROID AND CMAKE_ANDROID_ARCH_ABI STREQUAL "armeabi-v7a")
    enable_language(ASM)
    list(APPEND ROR_AS_SOURCES "${ROR_AS_DIR}/source/as_callfunc_arm_gcc.S")
endif()
add_library(ror_angelscript STATIC ${ROR_AS_SOURCES})
target_include_directories(ror_angelscript PUBLIC "${ROR_AS_DIR}/include")
target_compile_options(ror_angelscript PRIVATE -O2 -w)
set_target_properties(ror_angelscript PROPERTIES POSITION_INDEPENDENT_CODE ON)
# The SDK add-ons scripts use (string, array, math, vector3), built into the same library.
set(ROR_AS_ADDONS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../external/angelscript_addons")
target_sources(ror_angelscript PRIVATE
    "${ROR_AS_ADDONS_DIR}/scriptarray/scriptarray.cpp"
    "${ROR_AS_ADDONS_DIR}/scriptmath/scriptmath.cpp"
    "${ROR_AS_ADDONS_DIR}/scriptmath3d/scriptmath3d.cpp"
    "${ROR_AS_ADDONS_DIR}/scriptstdstring/scriptstdstring.cpp"
    "${ROR_AS_ADDONS_DIR}/scriptstdstring/scriptstdstring_utils.cpp"
)
target_include_directories(ror_angelscript PUBLIC "${ROR_AS_ADDONS_DIR}")
# Generic calling convention only: every binding (ours and the add-ons') goes through
# asIScriptGeneric, so no per-ABI assembly is exercised on phones / MinGW. Missions call a
# handful of functions per frame; the speed difference does not matter there.
target_compile_definitions(ror_angelscript PRIVATE AS_MAX_PORTABILITY)

# ----------------------------------------------------------------------------
# 1. Platform-independent Rigs of Rods Soft-Body Physics Core (`ror_core`)
# ----------------------------------------------------------------------------
add_library(ror_core STATIC
    core/BodyDirt.cpp
    core/BodyShell.cpp
    core/Windscreen.cpp
    core/CmdKeyInertia.cpp
    core/Collisions.cpp
    core/Differentials.cpp
    core/DynamicCollisions.cpp
    core/AudioDecoder.cpp
    core/Engine.cpp
    core/FlexBody.cpp
    core/LicensePlate.cpp
    core/Snowmen.cpp
    core/SnowmanShape.cpp
    core/OgreMeshConverter.cpp
    core/PointColDetector.cpp
    core/RoRActor.cpp
    core/RoRActorBike.cpp
    core/RoRActorSuspension.cpp
    core/RoRActorLoader.cpp
    core/RoRActorNetwork.cpp
    core/RoRActorParts.cpp
    core/RoRActorPhysics.cpp
    core/RoRDummy.cpp
    core/RoROccupants.cpp
    core/RoRWorld.cpp
    core/WorldSnapshot.cpp
    core/RoRTraffic.cpp
    core/RoRVehicleAI.cpp
    core/TorqueCurve.cpp
    core/RoRTruckCompat.cpp
    core/RoRDashboardData.cpp
    core/RoRActorLights.cpp
    core/MechanismProbe.cpp
)

target_include_directories(ror_core PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/core
)

target_compile_options(ror_core PRIVATE
    -O3
    -fno-math-errno
    -fno-trapping-math
    -ffp-contract=fast
    -Wall
    -Wextra
    -Wno-unused-parameter
    -Wno-sign-compare
)
if(ANDROID AND CMAKE_BUILD_TYPE STREQUAL "Release")
    target_compile_options(ror_core PRIVATE -fno-stack-protector -fomit-frame-pointer)
endif()
# Debug keeps -O3 (2000 Hz physics must stay real-time in the editor and test suite) but adds full debug info
# and frame pointers so gdb/perf backtraces through the physics core stay usable.
if(CMAKE_BUILD_TYPE STREQUAL "Debug")
    target_compile_options(ror_core PRIVATE -g -fno-omit-frame-pointer)
endif()
set_target_properties(ror_core PROPERTIES POSITION_INDEPENDENT_CODE ON)

# ----------------------------------------------------------------------------
# 2. Godot 4 C++ GDExtension (`RoRGDExtension`)
# ----------------------------------------------------------------------------
if(ROR_BUILD_GDEXTENSION)
    set(GODOTCPP_CUSTOM_API_FILE "${ROR_GODOT_CPP_DIR}/gdextension/extension_api.json" CACHE FILEPATH "" FORCE)
    set(GODOTCPP_DISABLE_EXCEPTIONS ON CACHE BOOL "" FORCE)
    set(GODOTCPP_SYMBOL_VISIBILITY "hidden" CACHE STRING "" FORCE)
    if(CMAKE_BUILD_TYPE STREQUAL "Release")
        set(GODOTCPP_TARGET "template_release" CACHE STRING "" FORCE)
    else()
        set(GODOTCPP_TARGET "template_debug" CACHE STRING "" FORCE)
    endif()

    add_subdirectory("${ROR_GODOT_CPP_DIR}" godot-cpp-build EXCLUDE_FROM_ALL)

    add_library(RoRGDExtension SHARED
        gdextension/RoRSimulationNode.cpp
        gdextension/SnowmanBindings.cpp
        gdextension/BodyShellBindings.cpp
        gdextension/RoRScriptEngine.cpp
        gdextension/register_types.cpp
    )

    target_link_libraries(RoRGDExtension PRIVATE
        ror_core
        ror_angelscript
        godot::cpp
    )

    target_compile_options(RoRGDExtension PRIVATE -O3 -fno-math-errno -fno-trapping-math -ffp-contract=fast)

    target_include_directories(RoRGDExtension PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/core
        ${CMAKE_CURRENT_SOURCE_DIR}/gdextension
    )

    # Match Godot .gdextension naming:
    # libRoRGDExtension.<platform>.<target>.<arch>.(so|dll)
    if(ANDROID)
        set(ROR_GDEXT_PLAT "android")
        if(CMAKE_ANDROID_ARCH_ABI STREQUAL "arm64-v8a")
            set(ROR_GDEXT_ARCH "arm64")
        else()
            set(ROR_GDEXT_ARCH "${CMAKE_ANDROID_ARCH_ABI}")
        endif()
        set(ROR_GDEXT_SUFFIX ".so")
    elseif(WIN32)
        set(ROR_GDEXT_PLAT "windows")
        set(ROR_GDEXT_ARCH "x86_64")
        set(ROR_GDEXT_SUFFIX ".dll")
    elseif(UNIX)
        set(ROR_GDEXT_PLAT "linux")
        set(ROR_GDEXT_ARCH "${CMAKE_SYSTEM_PROCESSOR}")
        set(ROR_GDEXT_SUFFIX ".so")
    endif()

    if(WIN32 AND GODOTCPP_TARGET STREQUAL "template_release")
        set_target_properties(RoRGDExtension PROPERTIES
            OUTPUT_NAME "rixof_physics"
            PREFIX ""
            SUFFIX ".dll"
            LIBRARY_OUTPUT_DIRECTORY "${ROR_GODOT_OUT_DIR}"
            RUNTIME_OUTPUT_DIRECTORY "${ROR_GODOT_OUT_DIR}"
        )
    else()
        set_target_properties(RoRGDExtension PROPERTIES
            OUTPUT_NAME "RoRGDExtension.${ROR_GDEXT_PLAT}.${GODOTCPP_TARGET}.${ROR_GDEXT_ARCH}"
            PREFIX "lib"
            SUFFIX "${ROR_GDEXT_SUFFIX}"
            LIBRARY_OUTPUT_DIRECTORY "${ROR_GODOT_OUT_DIR}"
            RUNTIME_OUTPUT_DIRECTORY "${ROR_GODOT_OUT_DIR}"
        )
    endif()

    if(CMAKE_BUILD_TYPE STREQUAL "Debug")
        target_compile_options(RoRGDExtension PRIVATE -g -fno-omit-frame-pointer)
    endif()
    if(UNIX AND NOT ANDROID AND CMAKE_BUILD_TYPE STREQUAL "Release")
        # Shipped Linux build: strip symbols like the Android/Windows release libraries
        target_link_options(RoRGDExtension PRIVATE -s)
    endif()

    if(ANDROID)
        target_link_libraries(RoRGDExtension PRIVATE log mediandk)
        # Android 15/16 16KB page-size compatibility (Pixel 8/9, Samsung S24/S25, Xiaomi 14/15, HyperOS 2+)
        target_link_options(RoRGDExtension PRIVATE "-Wl,-z,max-page-size=16384" "-Wl,-z,common-page-size=16384")
    elseif(MINGW)
        target_link_libraries(RoRGDExtension PRIVATE mfplat mfreadwrite mfuuid ole32)
        # Bundle libgcc, libstdc++, and winpthread 100% statically so the Windows .dll
        # depends ONLY on KERNEL32.dll + msvcrt.dll + standard Win10 Media Foundation DLLs!
        target_link_options(RoRGDExtension PRIVATE
            -static
            -static-libgcc
            -static-libstdc++
        )
    endif()
endif()

# ----------------------------------------------------------------------------
# 3. Automated C++ Tests (Level A Unit Tests & Level B Integration Tests)
# ----------------------------------------------------------------------------
if(ROR_BUILD_TESTS)
    enable_testing()

    add_executable(test_unit_physics tests/test_unit_physics.cpp)
    target_link_libraries(test_unit_physics PRIVATE ror_core)
    target_compile_definitions(test_unit_physics PRIVATE ROR_ASSETS_DIR="${CMAKE_CURRENT_SOURCE_DIR}/../../godot_project/assets")
    add_test(NAME LevelA_PhysicsUnitTests COMMAND test_unit_physics)

    add_executable(test_integration_ror tests/test_integration_ror.cpp)
    target_link_libraries(test_integration_ror PRIVATE ror_core)
    target_compile_definitions(test_integration_ror PRIVATE
        ROR_ASSETS_DIR="${CMAKE_CURRENT_SOURCE_DIR}/../../godot_project/assets"
        ROR_DEFAULT_TEST_MODS_DIR="${CMAKE_CURRENT_SOURCE_DIR}/../../../test-mods")
    add_test(NAME LevelB_IntegrationTests COMMAND test_integration_ror)

    # Truck-file compatibility layer (section configs, comment blocks, inertia, report). Real mods optional.
    add_executable(test_truck_compat tests/test_truck_compat.cpp)
    target_link_libraries(test_truck_compat PRIVATE ror_core)
    target_compile_definitions(test_truck_compat PRIVATE
        ROR_ASSETS_DIR="${CMAKE_CURRENT_SOURCE_DIR}/../../godot_project/assets"
        ROR_DEFAULT_TEST_MODS_DIR="${CMAKE_CURRENT_SOURCE_DIR}/../../../test-mods")
    add_test(NAME LevelB_TruckCompat COMMAND test_truck_compat)

    # Level C: third-party RoR mod fleet (local content only, never committed). Prints SKIP and passes when
    # RIXOF_TEST_MODS_DIR is unset and the default directory does not exist.
    set(ROR_TEST_MODS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../test-mods" CACHE PATH "Default local RoR mod fleet directory for test_mod_fleet")
    set(ROR_TEST_MODS_EXTRA "${CMAKE_CURRENT_SOURCE_DIR}/../../../ror-content/dafsemi" CACHE STRING "Extra ':'-separated mod dirs scanned by test_mod_fleet")
    add_executable(test_mod_fleet tests/test_mod_fleet.cpp)
    target_link_libraries(test_mod_fleet PRIVATE ror_core)
    target_compile_definitions(test_mod_fleet PRIVATE
        ROR_ASSETS_DIR="${CMAKE_CURRENT_SOURCE_DIR}/../../godot_project/assets"
        ROR_DEFAULT_TEST_MODS_DIR="${ROR_TEST_MODS_DIR}"
        ROR_DEFAULT_TEST_MODS_EXTRA="${ROR_TEST_MODS_EXTRA}")
    add_test(NAME LevelC_ModFleet COMMAND test_mod_fleet)
    set_tests_properties(LevelC_ModFleet PROPERTIES TIMEOUT 7200)
endif()

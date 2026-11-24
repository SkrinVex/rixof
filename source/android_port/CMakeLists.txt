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
# 1. Platform-independent Rigs of Rods Soft-Body Physics Core (`ror_core`)
# ----------------------------------------------------------------------------
add_library(ror_core STATIC
    core/CmdKeyInertia.cpp
    core/Collisions.cpp
    core/Differentials.cpp
    core/DynamicCollisions.cpp
    core/Engine.cpp
    core/FlexBody.cpp
    core/PointColDetector.cpp
    core/RoRActor.cpp
    core/RoRWorld.cpp
    core/TorqueCurve.cpp
)

target_include_directories(ror_core PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/core
)

target_compile_options(ror_core PRIVATE
    -O3
    -Wall
    -Wextra
    -Wno-unused-parameter
    -Wno-sign-compare
)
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
        gdextension/register_types.cpp
    )

    target_link_libraries(RoRGDExtension PRIVATE
        ror_core
        godot::cpp
    )

    target_include_directories(RoRGDExtension PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/core
        ${CMAKE_CURRENT_SOURCE_DIR}/gdextension
    )

    # Match Godot .gdextension naming:
    # libRoRGDExtension.<platform>.<target>.<arch>.so
    if(ANDROID)
        set(ROR_GDEXT_PLAT "android")
        if(CMAKE_ANDROID_ARCH_ABI STREQUAL "arm64-v8a")
            set(ROR_GDEXT_ARCH "arm64")
        else()
            set(ROR_GDEXT_ARCH "${CMAKE_ANDROID_ARCH_ABI}")
        endif()
    elseif(UNIX)
        set(ROR_GDEXT_PLAT "linux")
        set(ROR_GDEXT_ARCH "${CMAKE_SYSTEM_PROCESSOR}")
    endif()

    set_target_properties(RoRGDExtension PROPERTIES
        OUTPUT_NAME "RoRGDExtension.${ROR_GDEXT_PLAT}.${GODOTCPP_TARGET}.${ROR_GDEXT_ARCH}"
        PREFIX "lib"
        SUFFIX ".so"
        LIBRARY_OUTPUT_DIRECTORY "${ROR_GODOT_OUT_DIR}"
        RUNTIME_OUTPUT_DIRECTORY "${ROR_GODOT_OUT_DIR}"
    )

    if(ANDROID)
        target_link_libraries(RoRGDExtension PRIVATE log)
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
    target_compile_definitions(test_integration_ror PRIVATE ROR_ASSETS_DIR="${CMAKE_CURRENT_SOURCE_DIR}/../../godot_project/assets")
    add_test(NAME LevelB_IntegrationTests COMMAND test_integration_ror)
endif()

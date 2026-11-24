#include "RoRActor.h"
#include "RoRWorld.h"

#include <cassert>
#include <cmath>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>

using namespace Ogre;
using namespace RoR;

static std::string readFileStr(const std::string& path)
{
    std::ifstream ifs(path);
    if (!ifs.is_open())
    {
        std::cerr << "FAILED TO OPEN: " << path << "\n";
        assert(false && "Asset file missing");
    }
    std::ostringstream oss;
    oss << ifs.rdbuf();
    return oss.str();
}

static void verifyVehicleDrivingCycle(RoRWorld& world, const std::string& truckPath, float minDriveSpeedMs, float minDispMeters)
{
    assert(world.LoadVehicleFromFile(truckPath));
    Actor* a = world.GetActor();
    assert(a != nullptr);
    assert(a->ar_num_nodes > 50);
    assert(a->ar_num_beams > 200);
    assert(a->ar_num_wheels >= 4);
    assert(!a->ar_submesh_tris.empty());
    assert(a->ar_engine != nullptr);

    std::cout << "Loaded [" << a->ar_design_name << "] nodes=" << a->ar_num_nodes
              << " beams=" << a->ar_num_beams << " wheels=" << a->ar_num_wheels
              << " submeshTris=" << a->ar_submesh_tris.size()
              << " mass=" << a->ar_total_mass << " kg\n";

    // 1. Settle on terrain for 1.0s (2000 steps)
    world.StepExactSubsteps(2000);
    assert(a->GetActiveGroundContacts() >= 4);
    Vector3 startPos = a->GetPosition();

    // 2. Full throttle forward for 3.0s (6000 steps)
    a->SetParkingBrake(false);
    a->SetReverse(false);
    a->SetBrake(0.0f);
    a->SetThrottle(1.0f);
    world.StepExactSubsteps(6000);

    Vector3 drivePos = a->GetPosition();
    float driveDist = (drivePos - startPos).length();
    float speedMs = a->GetSpeedMs();
    std::cout << "  After 3.0s throttle: speed=" << speedMs << " m/s (" << (speedMs * 3.6f)
              << " km/h), disp=" << driveDist << " m, RPM=" << a->ar_engine->getRPM()
              << ", gear=" << a->ar_engine->getGear() << "\n";
    assert(speedMs >= minDriveSpeedMs);
    assert(driveDist >= minDispMeters);

    // 3. Steer right while accelerating for 1.2s (2400 steps)
    float rotBefore = a->GetRotation();
    a->SetSteering(0.9f);
    world.StepExactSubsteps(2400);
    float rotAfter = a->GetRotation();
    float rotDelta = std::fabs(rotAfter - rotBefore);
    std::cout << "  After 1.2s steering: rotDelta=" << rotDelta << " rad, hydroState=" << a->ar_hydro_dir_state << "\n";
    assert(std::fabs(a->ar_hydro_dir_state) > 0.2f);
    assert(rotDelta > 0.04f);

    // 4. Full braking to rest (3.0s = 6000 steps)
    a->SetSteering(0.0f);
    a->SetThrottle(0.0f);
    a->SetBrake(1.0f);
    world.StepExactSubsteps(6000);
    float stoppedSpeed = a->GetSpeedMs();
    std::cout << "  After 3.0s brake: speed=" << stoppedSpeed << " m/s\n";
    assert(stoppedSpeed < 1.5f);

    // 5. Reverse test (2.5s = 5000 steps)
    Vector3 revStart = a->GetPosition();
    a->SetBrake(0.0f);
    a->SetReverse(true);
    a->SetThrottle(1.0f);
    world.StepExactSubsteps(5000);
    float revDisp = (a->GetPosition() - revStart).dotProduct(a->GetDirection());
    std::cout << "  After 2.5s reverse: forwardDotDisp=" << revDisp << " m, gear=" << a->ar_engine->getGear() << "\n";
    assert(a->ar_engine->getGear() == -1);
    assert(revDisp < -1.0f);

    // 6. Verify deformable geometry extraction
    std::vector<RenderVertex> bodyVerts, wheelVerts;
    std::vector<RenderLineVertex> beamLines;
    world.BuildDeformableBodyTriangles(bodyVerts);
    world.BuildDeformableWheelTriangles(wheelVerts);
    world.BuildBeamSkeletonLines(beamLines, BeamOverlayMode::ALL_STRESS);
    assert(!bodyVerts.empty());
    assert(!wheelVerts.empty());
    assert(!beamLines.empty());
}

static void verifyBarrierImpactDeformation(RoRWorld& world, const std::string& truckPath)
{
    assert(world.LoadVehicleFromFile(truckPath, Vector3(-24.0f, 0.0f, 0.0f)));
    Actor* a = world.GetActor();
    assert(a != nullptr);

    // Settle 0.5s
    world.StepExactSubsteps(1000);

    // Accelerate straight toward the concrete barrier at lx = -42m (~18m ahead)
    Vector3 fwd = a->GetDirection();
    a->SetThrottle(1.0f);
    if (a->ar_engine) a->ar_engine->setGear(a->ar_engine->getNumGears());
    for (int i = 0; i < a->ar_num_nodes; ++i)
        a->ar_nodes[i].Velocity = fwd * 30.0f;

    // Simulate 1.2s (2400 steps) covering approach and high-speed barrier collision
    world.StepExactSubsteps(2400);

    int deformed = a->GetDeformedBeamCount();
    int broken = a->GetBrokenBeamCount();
    std::cout << "  Barrier crash test [" << a->ar_design_name << "]: deformedBeams=" << deformed
              << ", brokenBeams=" << broken << "\n";
    assert(deformed > 0 || broken > 0);
}

int main()
{
    const std::string assetsDir = ROR_ASSETS_DIR;
    const std::string gmCfg = readFileStr(assetsDir + "/config/simple2_groundmodel.cfg");
    const std::string tqCfg = readFileStr(assetsDir + "/config/torque_models.cfg");
    const std::string inCfg = readFileStr(assetsDir + "/config/inertia_models.cfg");

    RoRWorld world;
    assert(world.Initialize(gmCfg, tqCfg, inCfg));

    // Official GPLv3 vehicles from RigsOfRods/content + Android 4x4 test vehicle
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/ror_offroad.truck", 4.5f, 7.0f);
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/b6b0UID-semi.truck", 3.0f, 4.5f);
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/95bbUID-agoras.truck", 3.0f, 4.5f);

    // Crash deformation verification against concrete collision_box_t barrier
    verifyBarrierImpactDeformation(world, assetsDir + "/vehicles/ror_offroad.truck");

    // 1988 Honda Accord Hatchback (FlexBody + MeshWheels2 + advanced crumple-zone deformation)
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/accord/accord.truck", 4.0f, 6.0f);
    verifyBarrierImpactDeformation(world, assetsDir + "/vehicles/accord/accord.truck");

    std::cout << "ALL LEVEL B INTEGRATION TESTS PASSED.\n";
    return 0;
}

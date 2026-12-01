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
    // Spawn on the clear flat asphalt pad (same open zone as Accord test, away from crash barrier & gravel hills)
    assert(world.LoadVehicleFromFile(truckPath, Vector3(55.0f, 0.0f, 30.0f)));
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
              << " km/h), disp=" << driveDist << " m, pos=(" << drivePos.x << "," << drivePos.y << "," << drivePos.z
              << "), RPM=" << a->ar_engine->getRPM()
              << ", gear=" << a->ar_engine->getGear() << "\n";
    assert(speedMs >= minDriveSpeedMs);
    assert(driveDist >= minDispMeters);

    // 3. Steer right smoothly under controlled coasting/light throttle for 1.2s (2400 steps)
    float rotBefore = a->GetRotation();
    a->SetThrottle(0.10f);
    a->SetSteering(0.28f);
    world.StepExactSubsteps(2400);
    float rotAfter = a->GetRotation();
    float rotDelta = std::fabs(rotAfter - rotBefore);
    Vector3 steerPos = a->GetPosition();
    std::cout << "  After 1.2s steering: rotDelta=" << rotDelta << " rad, hydroState=" << a->ar_hydro_dir_state
              << ", pos=(" << steerPos.x << "," << steerPos.y << "," << steerPos.z << "), upY=" << a->GetUp().y << "\n";
    assert(std::fabs(a->ar_hydro_dir_state) > 0.2f);
    assert(rotDelta > 0.04f);

    // 4. Full braking to rest from highway speed (6.0s = 12000 steps)
    a->SetSteering(0.0f);
    a->SetThrottle(0.0f);
    a->SetBrake(1.0f);
    world.StepExactSubsteps(12000);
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
    std::cout << "  After 2.5s reverse: forwardDotDisp=" << revDisp << " m, speed=" << a->GetSpeedMs()
              << " m/s, RPM=" << a->ar_engine->getRPM() << ", gear=" << a->ar_engine->getGear()
              << ", brk=" << a->GetBrokenBeamCount() << ", punct=" << a->GetPuncturedWheelCount()
              << ", pos=(" << a->GetPosition().x << "," << a->GetPosition().y << "," << a->GetPosition().z
              << "), upY=" << a->GetUp().y << "\n";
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

static void verifyTransferCases(RoRWorld& world, const std::string& rig)
{
    auto load = [&](const std::string& sections) {
        auto text = rig;
        text.insert(text.rfind("\nend"), "\n" + sections + "\n");
        assert(world.LoadVehicleFromText(text, "drivetrain.truck"));
        return world.GetActor();
    };
    auto* a = load("transfercase\n2, 1, 1, 0, 2.5, 4\ninteraxles\n1, 2, d(ol)");
    assert(a->CanToggleTransferMode() && !a->CanToggleTransferRange());
    assert(a->GetInterAxleCount() == 0 && a->m_num_proped_wheels == 2);
    assert(a->ar_wheels[a->m_wheel_diffs[1]->di_idx_1].wh_propulsed != WheelPropulsion::NONE);
    a->ar_engine->setGear(1);
    const float high = a->ar_engine->getDriveRatio();
    a->ToggleTransferRange();
    assert(a->ar_engine->getDriveRatio() == high);
    a->ToggleTransferMode();
    assert(a->m_num_proped_wheels == 4 && a->CanToggleTransferRange());
    a->ToggleTransferRange();
    assert(std::abs(a->ar_engine->getDriveRatio() - high * 2.5f) < 0.001f);
    a->ToggleTransferRange();
    assert(std::abs(a->ar_engine->getDriveRatio() - high * 4.f) < 0.001f);
    a->ToggleTransferMode();
    assert(a->m_num_proped_wheels == 2 && std::abs(a->ar_engine->getDriveRatio() - high) < 0.001f);
    a = load("transfercase\n1, 2, 0, 0, 3");
    assert(!a->CanToggleTransferMode() && a->CanToggleTransferRange() && a->m_num_proped_wheels == 4);
    a = load("transfercase\n1, -1, 1, 1, 2");
    assert(!a->CanToggleTransferMode() && a->CanToggleTransferRange() && a->m_num_proped_wheels == 2);
    a = load("transfercase\n1, 99, 1, 1, 2\ninteraxles\n2, 1, d(olvs)");
    assert(!a->m_transfer_case && a->GetInterAxleCount() == 1);
    for (auto expected : {OPEN_DIFF, LOCKED_DIFF, VISCOUS_DIFF, SPLIT_DIFF, OPEN_DIFF})
    {
        assert(a->m_axle_diffs[0]->GetActiveDiffType() == expected);
        a->CycleDifferentials(true);
    }
    a->CycleDifferentials(false);
    for (int i = 0; i < a->m_num_wheel_diffs; ++i)
        assert(a->m_wheel_diffs[i]->GetActiveDiffType() == VISCOUS_DIFF);
}

int main()
{
    const std::string assetsDir = ROR_ASSETS_DIR;
    const std::string gmCfg = readFileStr(assetsDir + "/config/simple2_groundmodel.cfg");
    const std::string tqCfg = readFileStr(assetsDir + "/config/torque_models.cfg");
    const std::string inCfg = readFileStr(assetsDir + "/config/inertia_models.cfg");

    RoRWorld world;
    assert(world.Initialize(gmCfg, tqCfg, inCfg));

    // Authentic 2000 Hz stability regression across all Gavril MV4 variants (MV4, MV4R, MV4S):
    // scaled meshwheels2 rim defaults keep rear suspension numerically damped at PHYSICS_DT = 0.5 ms
    // at rest, under full-lock stationary steering, and under powered cornering/drift.
    assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/gavril_mv4/gavrilmv4s.truck"));
    Actor* mv4sIdle = world.GetActor();
    assert(mv4sIdle != nullptr);
    mv4sIdle->SetThrottle(0.0f);
    mv4sIdle->SetBrake(0.0f);
    mv4sIdle->SetSteering(0.0f);
    mv4sIdle->SetParkingBrake(false);
    const Vector3 mv4sStart = mv4sIdle->GetPosition();
    world.StepExactSubsteps(20000);
    std::cout << "  Idle MV4S 2000Hz FULL: speed=" << mv4sIdle->GetSpeedMs() << "m/s, moved="
              << (mv4sIdle->GetPosition() - mv4sStart).length() << "m, deformed="
              << mv4sIdle->GetDeformedBeamCount() << "\n";
    assert(mv4sIdle->GetDeformedBeamCount() == 0);
    assert(mv4sIdle->GetBrokenBeamCount() == 0);
    assert(mv4sIdle->GetSpeedMs() < 0.25f);

    // Stationary full-lock steering must not plastically deform rear suspension or spin the chassis.
    for (const char* config : {"gavrilmv4.truck", "gavrilmv4r.truck", "gavrilmv4s.truck"})
    {
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/gavril_mv4/" + config));
        Actor* steerMv4 = world.GetActor();
        assert(steerMv4 && steerMv4->ar_engine);
        world.StepExactSubsteps(2000);
        steerMv4->SetThrottle(0.0f);
        steerMv4->SetBrake(0.0f);
        steerMv4->SetParkingBrake(false);
        const float steerRot0 = steerMv4->GetRotation();
        steerMv4->SetSteering(1.0f);
        world.StepExactSubsteps(2000);
        assert(steerMv4->GetDeformedBeamCount() == 0);
        assert(steerMv4->GetBrokenBeamCount() == 0);
        steerMv4->SetSteering(-1.0f);
        world.StepExactSubsteps(2000);
        const float steerYawDelta = std::fabs(steerMv4->GetRotation() - steerRot0);
        std::cout << "  Stationary " << config << " full-lock steering: yawDelta=" << steerYawDelta
                  << " rad, speed=" << steerMv4->GetSpeedMs() << "m/s, deformed="
                  << steerMv4->GetDeformedBeamCount() << "\n";
        assert(steerMv4->GetDeformedBeamCount() == 0);
        assert(steerMv4->GetBrokenBeamCount() == 0);
        assert(steerMv4->GetSpeedMs() < 0.5f);
        assert(steerYawDelta < 0.1f);
    }

    // Gentle and spirited powered turns/drifts on MV4, MV4R, MV4S at strict 2000 Hz.
    for (const char* config : {"gavrilmv4.truck", "gavrilmv4r.truck", "gavrilmv4s.truck"})
    {
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/gavril_mv4/" + config));
        Actor* poweredTurn = world.GetActor();
        assert(poweredTurn && poweredTurn->ar_engine);
        world.StepExactSubsteps(2000);
        poweredTurn->SetBrake(0.0f);
        poweredTurn->SetParkingBrake(false);
        poweredTurn->SetSteering(0.35f);
        poweredTurn->SetThrottle(0.15f);
        world.StepExactSubsteps(6000);
        // Escalate to spirited drift/cornering (55% throttle + countersteer)
        poweredTurn->SetThrottle(0.55f);
        poweredTurn->SetSteering(-0.65f);
        world.StepExactSubsteps(6000);
        std::cout << "  Powered turn/drift " << config << ": speed=" << poweredTurn->GetSpeedMs()
                  << "m/s, deformed=" << poweredTurn->GetDeformedBeamCount()
                  << ", broken=" << poweredTurn->GetBrokenBeamCount() << "\n";
        assert(poweredTurn->GetDeformedBeamCount() == 0);
        assert(poweredTurn->GetBrokenBeamCount() == 0);
    }

    verifyTransferCases(world, readFileStr(assetsDir + "/vehicles/ror_offroad.truck"));

    // Camera frame keeps its handedness as the physical chassis rolls.
    assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/accord/accord.truck"));
    auto* accord = world.GetActor();
    const float upright = accord->GetUp().y;
    Quaternion roll(Degree(180), Vector3::UNIT_X);
    for (int i = 0; i < accord->ar_num_nodes; ++i)
        accord->ar_nodes[i].RelPosition = roll * accord->ar_nodes[i].RelPosition;
    assert(upright > 0.9f && accord->GetUp().y < -0.9f);

    // Official GPLv3 vehicles from RigsOfRods/content + Android 4x4 test vehicle
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/ror_offroad.truck", 4.5f, 7.0f);
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/b6b0UID-semi.truck", 3.0f, 4.5f);
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/95bbUID-agoras.truck", 3.0f, 4.5f);

    // Crash deformation verification against concrete collision_box_t barrier
    verifyBarrierImpactDeformation(world, assetsDir + "/vehicles/ror_offroad.truck");

    // 1988 Honda Accord Hatchback (FlexBody + MeshWheels2 + advanced crumple-zone deformation)
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/accord/accord.truck", 8.0f, 10.0f);

    // Verify Accord fusedrag, TC/ABS parsing, and Manual gearbox launch (brake -> shift up -> gas)
    {
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/accord/accord.truck", Vector3(55.0f, 0.0f, 30.0f)));
        Actor* a = world.GetActor();
        assert(a != nullptr && a->ar_engine != nullptr);
        assert(a->m_has_fusedrag);
        assert(a->tc_mode);
        assert(a->alb_mode);
        world.StepExactSubsteps(2000);

        // AUTO forward acceleration check: 0..6.0s on flat asphalt must exceed 60 km/h
        a->SetBrake(0.0f);
        a->SetReverse(false);
        a->SetThrottle(1.0f);
        world.StepExactSubsteps(12000);
        float autoSpdKmh = a->GetSpeedKmh();
        std::cout << "  Accord 6.0s open-pad AUTO: speed=" << autoSpdKmh << " km/h, gear=" << a->ar_engine->getGear() << "\n";
        assert(autoSpdKmh > 60.0f);

        // Hardcore MANUAL + CLUTCH check: stopped car enters Neutral, requires clutch to shift 0->1->2,
        // rev + release clutch -> accelerates cleanly without auto-shifting!
        world.ResetVehicle();
        world.StepExactSubsteps(2000);
        a->ar_engine->setAutoMode(SimGearboxMode::MANUAL);
        a->SetBrake(1.0f);
        world.StepExactSubsteps(500);
        assert(a->ar_engine->getGear() == 0);
        a->ShiftGearUp(); // Blocked without clutch!
        assert(a->ar_engine->getGear() == 0);
        a->SetClutch(1.0f);
        a->ShiftGearUp(); // 0 -> 1
        a->ShiftGearUp(); // 1 -> 2
        assert(a->ar_engine->getGear() == 2);
        a->SetBrake(0.0f);
        a->SetThrottle(1.0f);
        world.StepExactSubsteps(400); // Rev engine before clutch drop
        a->SetClutch(0.0f);
        world.StepExactSubsteps(6000); // 3.0s
        float manSpdKmh = a->GetSpeedKmh();
        std::cout << "  Accord 3.0s MANUAL+CLUTCH gear 2 launch: speed=" << manSpdKmh << " km/h, RPM="
                  << a->ar_engine->getRPM() << ", clutch=" << a->ar_engine->getClutch() << "\n";
        assert(manSpdKmh > 25.0f);
        assert(a->ar_engine->getGear() == 2); // Must NOT auto-shift in MANUAL mode
    }

    verifyBarrierImpactDeformation(world, assetsDir + "/vehicles/accord/accord.truck");

    // Verify Static Broadphase, RIGID / LITE chassis mode, and Adaptive FlexBody skinning
    {
        // 1. Static collision broadphase box queries (world coords around ProvingGround spawn 512,512)
        Collisions* cols = world.GetCollisions();
        assert(cols != nullptr);
        assert(!cols->hasStaticCollisionInBox(AxisAlignedBox(Vector3(300.0f, 0.0f, 300.0f), Vector3(305.0f, 3.0f, 305.0f))));
        assert(cols->hasStaticCollisionInBox(AxisAlignedBox(
            Vector3(ProvingGroundTerrain::SPAWN_X - 38.0f, 0.0f, ProvingGroundTerrain::SPAWN_Z - 2.0f),
            Vector3(ProvingGroundTerrain::SPAWN_X - 34.0f, 3.0f, ProvingGroundTerrain::SPAWN_Z + 2.0f))));

        // 2. LITE 120 Hz mode: crisp acceleration, drift-ready steering, ZERO rubber-ball bounce, sparks & minimal damage!
        world.SetPhysicsDetail(1);
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/accord/accord.truck", Vector3(55.0f, 0.0f, 30.0f)));
        Actor* a = world.GetActor();
        world.StepExactSubsteps(2000);
        assert(a->IsRigidChassisActive() && a->IsLitePhysicsActive() && a->GetActiveBeamCount() == 0);
        a->SetParkingBrake(false);
        a->SetThrottle(1.0f);
        world.StepExactSubsteps(12000);
        const float rigidSpd = a->GetSpeedKmh();
        assert(rigidSpd > 58.0f);
        const Vector3 dir0 = a->GetDirection();
        a->SetSteering(0.75f);
        world.StepExactSubsteps(3000);
        const Vector3 dir1 = a->GetDirection();
        const float yawDeg = std::acos(std::clamp(dir0.x * dir1.x + dir0.z * dir1.z, -1.0f, 1.0f)) * 57.29578f;
        std::cout << "  LITE 120Hz Accord: speed=" << rigidSpd << " km/h, yawDeg=" << yawDeg << ", upY=" << a->GetUp().y << "\n";
        assert(yawDeg > 35.0f);
        assert(a->GetDeformedBeamCount() == 0 && a->GetBrokenBeamCount() == 0);

        // Barrier crash in LITE mode: ZERO rubber-ball rebound, emits sparks, records front minimal damage!
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/accord/accord.truck", Vector3(-24.0f, 0.0f, 0.0f)));
        a = world.GetActor();
        world.StepExactSubsteps(1000);
        const Vector3 fwd = a->GetDirection();
        a->SetParkingBrake(false);
        a->SetThrottle(1.0f);
        // Launch cleanly into barrier by updating node velocities + re-capturing LITE velocity
        for (int i = 0; i < a->ar_num_nodes; ++i) a->ar_nodes[i].Velocity = fwd * 28.0f;
        world.SetPhysicsDetail(0);
        world.SetPhysicsDetail(1);
        world.StepExactSubsteps(1600);
        const float postRebound = (a->ar_nodes[0].Velocity.dotProduct(fwd));
        float lz[9] = {};
        float lEng = 0.0f;
        a->GetLiteDamageZones(lz, lEng);
        assert(a->GetDeformedBeamCount() == 0 && a->GetBrokenBeamCount() == 0);
        assert(postRebound > -4.5f); // NO bouncy rubber-ball rebound!
        assert(lz[0] > 0.25f);       // Minimal front impact damage recorded!
        std::cout << "  Accord LITE 120Hz mode: speed=" << rigidSpd << " km/h, yaw=" << yawDeg
                  << " deg, barrier rebound=" << postRebound << " m/s, frontDmg=" << lz[0] << "\n";

        // 3. Adaptive FlexBody: rigid motion skips reskinning, local deformation triggers reskinning immediately
        RawMeshData synthMesh;
        synthMesh.materialName = "test_mat";
        synthMesh.positions = {Vector3(0, 0, 0), Vector3(0.5f, 0, 0), Vector3(0, 0.5f, 0), Vector3(0.5f, 0.5f, 0)};
        synthMesh.normals = {Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1), Vector3(0, 0, 1)};
        synthMesh.uvs = {Vector2(0, 0), Vector2(1, 0), Vector2(0, 1), Vector2(1, 1)};
        synthMesh.indices = {0, 1, 2, 1, 3, 2};
        FlexBodyDef fbDef;
        fbDef.refNode = 0; fbDef.xNode = 1; fbDef.yNode = 8;
        fbDef.meshName = "synth.mesh";
        fbDef.forsetNodes = {0, 1, 8, 9, 16, 17};
        FlexBodyInstance fb;
        assert(fb.Init(*a, fbDef, synthMesh));
        assert(fb.IsAnchored());
        const uint64_t rev0 = fb.GetMeshRevision();
        // Pure rigid translation + rotation of all nodes -> must NOT reskin!
        Quaternion qRot(Degree(25.0f), Vector3::UNIT_Y);
        for (int i = 0; i < a->ar_num_nodes; ++i)
            a->ar_nodes[i].AbsPosition = qRot * a->ar_nodes[i].AbsPosition + Vector3(12.0f, 3.0f, -7.0f);
        assert(!fb.ComputeAdaptive(*a, 0.0025f));
        assert(fb.GetMeshRevision() == rev0);
        // Local deformation (stretching nodes 1..7 relative to node 0 by > threshold) -> MUST reskin immediately!
        for (size_t k = 1; k < fbDef.forsetNodes.size(); ++k)
            a->ar_nodes[fbDef.forsetNodes[k]].AbsPosition += Vector3(0.05f * static_cast<float>(k), 0.0f, 0.0f);
        assert(fb.ComputeAdaptive(*a, 0.0025f));
        assert(fb.GetMeshRevision() == rev0 + 1);
        std::cout << "  Adaptive FlexBody: rigid motion skipped reskin, 5cm deform triggered rev " << rev0 << " -> " << fb.GetMeshRevision() << "\n";

        // Restore FULL mode cleanly
        world.SetPhysicsDetail(0);
    }

    // Verify RoRnet Soft-Body Multiplayer Sync, Proxy Fallback, Hot-Swap & Inter-Actor Safety
    {
        const std::string accordText = readFileStr(assetsDir + "/vehicles/accord/accord.truck");
        const std::string buggyText = readFileStr(assetsDir + "/vehicles/ror_offroad.truck");
        assert(world.LoadVehicleFromText(accordText, "accord.truck", Vector3(40.0f, 0.0f, 20.0f)));
        int remoteIdx = world.SpawnAdditionalVehicleAt(accordText, "accord.truck", Vector3(60.0f, 0.0f, 20.0f), 0.0f);
        assert(remoteIdx == 1);
        assert(world.SetActorNetworked(remoteIdx, true));
        assert(world.GetActorAt(remoteIdx)->IsNetworked());

        // Settle & drive local actor 0 forward with headlights + left blinker + throttle
        Actor* localA = world.GetActorAt(0);
        Actor* remoteA = world.GetActorAt(1);
        localA->ar_headlights_on = true;
        localA->ar_blinker_mode = 1;
        localA->SetParkingBrake(false);
        localA->SetThrottle(1.0f);
        world.StepExactSubsteps(2000);
        localA->ar_nodes[0].nd_damaged = true;

        // Pack two snapshots 66ms apart (15 Hz) and feed to remote actor 1
        std::vector<uint8_t> pkt1 = world.PackActorNetworkState(0, 1000);
        assert(pkt1.size() > 100);
        world.StepExactSubsteps(132); // 66 ms
        std::vector<uint8_t> pkt2 = world.PackActorNetworkState(0, 1066);
        assert(pkt2.size() == pkt1.size());

        assert(world.PushActorNetworkState(1, pkt1.data(), pkt1.size(), 1000.0));
        assert(world.PushActorNetworkState(1, pkt2.data(), pkt2.size(), 1066.0));
        assert(!remoteA->IsNetworkProxyMode());

        // Interpolate remote actor at 1066 + 90 = 1156 ms (exact match to pkt2 timestamp)
        world.UpdateNetworkActors(1156.0);
        const float posErr = (remoteA->GetPosition() - localA->GetPosition()).length();
        assert(posErr < 0.05f);
        assert(remoteA->ar_headlights_on);
        assert(remoteA->ar_blinker_mode == 1);
        assert(remoteA->ar_nodes[0].nd_damaged);

        // Hot-swap remote actor 1 to a different vehicle (Buggy) -> must enter Proxy 6-DOF fallback when receiving Accord packets!
        assert(world.ReplaceVehicleAtFromText(1, buggyText, "ror_offroad.truck"));
        remoteA = world.GetActorAt(1);
        assert(remoteA != nullptr && remoteA->IsNetworked());
        assert(world.PushActorNetworkState(1, pkt1.data(), pkt1.size(), 2000.0));
        assert(world.PushActorNetworkState(1, pkt2.data(), pkt2.size(), 2066.0));
        assert(remoteA->IsNetworkProxyMode());
        world.UpdateNetworkActors(2156.0);
        const float proxyPosErr = (remoteA->GetPosition() - localA->GetPosition()).length();
        assert(proxyPosErr < 0.35f);

        // SwitchNextActor must skip networked remote actors
        world.SwitchNextActor();
        assert(world.GetActiveActorIndex() == 0);

        // Two-way impact test: fast NETWORKED_OK actor slamming into parked LOCAL_SIMULATED actor
        // must continuously collide at 2000 Hz (zero tunneling), immediately deform & push parked local actor!
        assert(world.LoadVehicleFromText(accordText, "accord.truck", Vector3(40.0f, 0.0f, 20.0f)));
        world.StepExactSubsteps(600); // settle parked local Accord
        const Vector3 parkedPos0 = world.GetActorAt(0)->GetPosition();
        const int rCrashIdx = world.SpawnRemoteVehicleAt(accordText, "accord.truck", parkedPos0 + Vector3(4.6f, 0.0f, 0.0f), 0.0f);
        assert(rCrashIdx == 1);
        Actor* parkedLocal = world.GetActorAt(0);
        Actor* rammingRemote = world.GetActorAt(1);
        for (int i = 0; i < rammingRemote->ar_num_nodes; ++i)
            rammingRemote->ar_nodes[i].Velocity = Vector3(-22.0f, 0.0f, 0.0f);
        rammingRemote->UpdateBoundingBoxes();
        world.StepExactSubsteps(250); // 125 ms continuous approach + collision
        const int localDefAfterRam = parkedLocal->GetDeformedBeamCount();
        const float localDispAfterRam = (parkedLocal->GetPosition() - parkedPos0).length();
        assert(localDefAfterRam > 0 && localDispAfterRam > 0.15f);

        // Clean removal of remote actor
        assert(world.RemoveVehicleAt(1));
        assert(world.GetActorCount() == 1);
        std::cout << "  RoRnet Multiplayer Sync: pkt=" << pkt1.size() << "B, fullPosErr=" << (posErr * 1000.0f)
                  << "mm, proxyPosErr=" << (proxyPosErr * 1000.0f) << "mm, remoteRamDef=" << localDefAfterRam
                  << ", disp=" << localDispAfterRam << "m, hotSwap+Remove OK\n";
    }

    // Verify Build 11 Physics Features: Node Grabber, Tow Rope, Ties/Lockgroups, Exhausts/SoundSources/Animators/Triggers,
    // TyrePressure, CruiseControl, Live In-Place Repair, and Command-Progress Network Packing!
    {
        const std::string accordText = readFileStr(assetsDir + "/vehicles/accord/accord.truck");
        assert(world.LoadVehicleFromText(accordText, "accord.truck", Vector3(20.0f, 0.0f, 20.0f)));
        world.StepExactSubsteps(400);
        Actor* car = world.GetActorAt(0);
        assert(car != nullptr);

        // 1. Node Grabber lift test (lifts corner node upward cleanly without NaN/explosion)
        const NodeNum_t grabNode = car->FindFrontOrRearTowNode(false);
        assert(grabNode != NODENUM_INVALID);
        const Vector3 p0 = car->ar_nodes[grabNode].AbsPosition;
        assert(world.SetNodeGrab(0, grabNode, p0 + Vector3(0.0f, 1.5f, 0.0f), 1.5f));
        world.StepExactSubsteps(600);
        const float liftDy = car->ar_nodes[grabNode].AbsPosition.y - p0.y;
        assert(liftDy > 0.25f && liftDy < 3.0f);
        world.ClearNodeGrab();
        world.StepExactSubsteps(1200); // let lifted chassis rail settle back onto wheels cleanly

        // 2. Tyre Pressure adjustment (15..95 PSI) stays stable
        car->SetTyrePressure(20.0f);
        assert(std::fabs(car->GetTyrePressure() - 20.0f) < 0.1f);
        world.StepExactSubsteps(100);
        car->SetTyrePressure(85.0f);
        assert(std::fabs(car->GetTyrePressure() - 85.0f) < 0.1f);
        world.StepExactSubsteps(100);
        car->SetTyrePressure(50.0f);

        // 3. Cruise Control accelerates & maintains target speed
        world.ResetVehicle();
        world.StepExactSubsteps(400);
        car->SetParkingBrake(false);
        car->SetCruiseControl(true, 12.0f); // 43.2 km/h
        assert(car->IsCruiseControlActive());
        world.StepExactSubsteps(3000); // 1.5s
        assert(car->GetSpeedMs() > 3.5f);
        car->SetBrake(0.5f);
        world.StepExactSubsteps(80);
        assert(!car->IsCruiseControlActive()); // braking disengages cruise control!
        car->SetBrake(0.0f);

        // 4. Quick Tow Rope between two vehicles (4x4 Buggy towing Accord) pulls rear car cleanly
        const std::string buggyText = readFileStr(assetsDir + "/vehicles/ror_offroad.truck");
        assert(world.LoadVehicleFromText(buggyText, "ror_offroad.truck", Vector3(20.0f, 0.0f, 20.0f)));
        world.StepExactSubsteps(300);
        const Vector3 leadPos0 = world.GetActorAt(0)->GetPosition();
        const int towedIdx = world.SpawnAdditionalVehicleAt(accordText, "accord.truck", leadPos0 - world.GetActorAt(0)->GetDirection() * 6.5f, 0.0f);
        assert(towedIdx == 1);
        world.SetActiveActor(0);
        world.GetActorAt(1)->SetParkingBrake(false);
        world.GetActorAt(0)->SetParkingBrake(false);
        world.StepExactSubsteps(200);
        const Vector3 towedPos0 = world.GetActorAt(1)->GetPosition();
        const int towId = world.ToggleQuickTowRope(0);
        assert(towId > 0 && !world.GetTethers().empty());
        world.GetActorAt(0)->SetThrottle(1.0f);
        world.StepExactSubsteps(4000); // 2.0s towing!
        const float towedDist = (world.GetActorAt(1)->GetPosition() - towedPos0).length();
        assert(towedDist > 2.0f);
        assert(world.ToggleQuickTowRope(0) < 0 && world.GetTethers().empty());

        // 5. Live In-Place Repair heals deformed & broken beams without teleporting to spawn
        Actor* dmgCar = world.GetActorAt(0);
        const Vector3 preRepairPos = dmgCar->GetPosition();
        int brokenBefore = 0;
        for (int bi = 0; bi < std::min(15, dmgCar->ar_num_beams); ++bi)
        {
            if (dmgCar->ar_beams[bi].bm_type == BEAM_NORMAL && dmgCar->ar_beams[bi].bounded == NOSHOCK)
            {
                dmgCar->ar_beams[bi].bm_broken = true;
                dmgCar->ar_beams[bi].bm_disabled = true;
                dmgCar->ar_beams[bi].L *= 1.35f;
                brokenBefore++;
            }
        }
        assert(brokenBefore > 0 && dmgCar->GetBrokenBeamCount() >= brokenBefore);
        for (int step = 0; step < 30; ++step)
            world.RepairActorInPlaceStep(0, 0.05f);
        assert(dmgCar->GetBrokenBeamCount() == 0);
        assert((dmgCar->GetPosition() - preRepairPos).length() < 1.0f); // repaired IN PLACE, not teleported!

        // 6. Parser support for exhausts, ties, ropes, lockgroups, triggers, animators, soundsources, forwardcommands/importcommands
        const std::string extMod =
            "RixofFeatureTest\n"
            "globals\n1200, 0, metal\n"
            "forwardcommands\nimportcommands\nlockgroup_default_nolock\n"
            "nodes\n"
            "0, 0.0, 0.5, 0.0\n"
            "1, 1.0, 0.5, 0.0\n"
            "2, 0.0, 1.5, 0.0\n"
            "3, 1.0, 1.5, 0.0\n"
            "4, 0.0, 0.5, 1.0, x\n"
            "5, 1.0, 0.5, 1.0, y\n"
            "beams\n0, 1\n1, 3\n3, 2\n2, 0\n0, 4\n1, 5\n4, 5\n2, 4\n3, 5\n"
            "exhausts\n0, 1, custom_smoke\n"
            "ties\n0, 4.0, 0.1, 0.2, 2.0, v, 150000, 1\n"
            "ropes\n2, 5\n"
            "lockgroups\n1, 0, 1\n"
            "triggers\n0, 2, 0.85, 1.15, 1, 2\n"
            "animators\n1, 2, 2.0, throttle, shortlimit:0.8, longlimit:1.2\n"
            "soundsources\n0, tracks/custom_horn\n"
            "soundsources2\n1, -1, tracks/custom_turbo\n"
            "end\n";
        assert(world.LoadVehicleFromText(extMod, "feature_test.truck", Vector3(30.0f, 0.0f, 30.0f)));
        Actor* ft = world.GetActorAt(0);
        assert(ft->ar_forward_commands && ft->ar_import_commands && ft->ar_lockgroup_default_nolock);
        assert(ft->ar_exhaust_pos_node == 4 && ft->ar_exhaust_dir_node == 5);
        assert(ft->ar_exhausts.size() == 2); // 1 explicit `exhausts` + 1 legacy 'x'/'y' node pair
        assert(ft->ar_ties.size() == 1);
        assert(ft->ar_ropes.size() == 1);
        assert(ft->ar_lockgroups.size() == 2);
        assert(ft->ar_triggers.size() == 1);
        assert(ft->ar_animators.size() == 1);
        assert(ft->ar_soundsources.size() == 2);
        world.StepExactSubsteps(100);

        std::cout << "  Build 11 Physics Features: NodeGrab lift=" << liftDy << "m, TowRope dist=" << towedDist
                  << "m, LiveRepair healed=" << brokenBefore << " beams in-place, ExtSections parsed OK\n";
    }

    // 7. Full-Fleet 2000 Hz Stability Audit (every catalog vehicle, trailer, and representative load)
    {
        struct FleetEntry {
            const char* relPath;
            const char* label;
            bool drivable;
            int maxAllowedDeformed;
        };
        const FleetEntry fleet[] = {
            {"/vehicles/accord/accord.truck", "Accord A", true, 2},
            {"/vehicles/accord/accordb.truck", "Accord B", true, 2},
            {"/vehicles/accord/accordc.truck", "Accord C", true, 2},
            {"/vehicles/accord/accordd.truck", "Accord D", true, 0},
            {"/vehicles/gavril_mv4/gavrilmv4.truck", "Gavril MV4", true, 0},
            {"/vehicles/gavril_mv4/gavrilmv4r.truck", "Gavril MV4R", true, 0},
            {"/vehicles/gavril_mv4/gavrilmv4s.truck", "Gavril MV4S", true, 0},
            {"/vehicles/scania_r560/a234UID-ScaniaR560sidepipe.truck", "Scania R560 Semi", true, 0},
            {"/vehicles/scania_r560/a234UID-ScaniaR560rigid.truck", "Scania R560 Rigid", true, 0},
            {"/vehicles/skid_pack/Pump-Lift.truck", "Pump-Lift", true, 0},
            {"/vehicles/ekeri/korppi-201012111600-ekeri.trailer", "Ekeri Semi-Trailer", false, 0},
            {"/vehicles/ekeri/korppi-201012111600-ekerigid.trailer", "Ekeri Drawbar", false, 0},
            {"/vehicles/cone_pack/LargeCone.load", "LargeCone", false, 0},
            {"/vehicles/industrial_loads/500kva_gen.load", "500kVA Generator", false, 0},
            {"/vehicles/rock_pack/4-ton-rock.load", "4-Ton Rock", false, 0},
            {"/vehicles/skid_pack/CAT-262D-skid1.load", "CAT 262D Skid", false, 0},
        };

        std::cout << "  [Full-Fleet 2000 Hz Stability Audit]\n";
        world.SetPhysicsDetail(0); // strict FULL 2000 Hz!
        int fleetFailures = 0;
        for (const auto& entry : fleet)
        {
            const std::string text = readFileStr(assetsDir + entry.relPath);
            assert(!text.empty());
            assert(world.LoadVehicleFromText(text, entry.label, Vector3(55.0f, 0.0f, 30.0f)));
            Actor* a = world.GetActorAt(0);
            assert(a != nullptr);
            assert(world.GetPhysicsDetail() == 0);

            a->SetParkingBrake(false);
            a->SetThrottle(0.0f);
            a->SetBrake(0.0f);
            a->SetSteering(0.0f);
            world.StepExactSubsteps(2400); // 1.2s settle at strict 2000 Hz
            const int defSettle = a->GetDeformedBeamCount();

            int defSteerL = defSettle, defSteerR = defSettle;
            if (entry.drivable)
            {
                a->SetSteering(1.0f);
                world.StepExactSubsteps(1200); // 0.6s full-lock left
                defSteerL = a->GetDeformedBeamCount();
                a->SetSteering(-1.0f);
                world.StepExactSubsteps(1200); // 0.6s full-lock right
                defSteerR = a->GetDeformedBeamCount();
                a->SetSteering(0.0f);
                if (a->HasEngine())
                {
                    a->SetThrottle(0.35f);
                    world.StepExactSubsteps(1600); // 0.8s smooth drive
                    a->SetThrottle(0.0f);
                }
            }

            const Vector3 pos = a->GetPosition();
            assert(std::isfinite(pos.x) && std::isfinite(pos.y) && std::isfinite(pos.z));
            const int defB = a->GetDeformedBeamCount();
            const int brkB = a->GetBrokenBeamCount();
            std::cout << "    - " << entry.label << ": nodes=" << a->ar_num_nodes
                      << " beams=" << a->ar_num_beams
                      << " def=" << defB << " (settle=" << defSettle << ",L=" << defSteerL << ",R=" << defSteerR << ")"
                      << " brk=" << brkB
                      << " spd=" << a->GetSpeedKmh() << " km/h" << std::endl;
            if (defSettle != 0 || brkB != 0 || defB > entry.maxAllowedDeformed)
                fleetFailures++;
        }
        assert(fleetFailures == 0);
    }

    // 8. Upside-down roof stability regression (implicit Coulomb friction prevents self-spinning on asphalt)
    {
        world.SetPhysicsDetail(0);
        const std::string mv4sText = readFileStr(assetsDir + "/vehicles/gavril_mv4/gavrilmv4s.truck");
        assert(world.LoadVehicleFromText(mv4sText, "gavrilmv4s.truck", Vector3(55.0f, 0.0f, 30.0f)));
        Actor* a = world.GetActorAt(0);
        assert(a != nullptr);
        a->SetParkingBrake(false);
        a->SetThrottle(0.0f);
        a->SetBrake(0.0f);
        a->SetSteering(0.0f);
        world.StepExactSubsteps(400);

        // Flip 180 deg around forward axis and rest gently on roof
        const Vector3 ctr = a->GetOrbitCenter();
        const Vector3 fwd = a->GetDirection().normalisedCopy();
        Quaternion qFlip(Radian(Math::PI), fwd);
        float minY = 1e9f;
        for (int i = 0; i < a->ar_num_nodes; ++i)
        {
            a->ar_nodes[i].AbsPosition = ctr + qFlip * (a->ar_nodes[i].AbsPosition - ctr);
            minY = std::min(minY, a->ar_nodes[i].AbsPosition.y);
        }
        for (int i = 0; i < a->ar_num_nodes; ++i)
        {
            a->ar_nodes[i].AbsPosition.y += (-minY + 0.02f);
            a->ar_nodes[i].RelPosition = a->ar_nodes[i].AbsPosition - a->ar_origin;
            a->ar_nodes[i].Velocity = Vector3::ZERO;
            a->ar_nodes[i].Forces = Vector3::ZERO;
        }
        world.StepExactSubsteps(4000); // 2s settle on roof
        const Vector3 d0 = a->GetDirection();
        const float yaw0 = std::atan2(d0.z, d0.x);
        world.StepExactSubsteps(16000); // 8s resting upside down with zero inputs
        const Vector3 d1 = a->GetDirection();
        const float yaw1 = std::atan2(d1.z, d1.x);
        float dyaw = std::fabs(yaw1 - yaw0);
        if (dyaw > Math::PI) dyaw = 2.0f * Math::PI - dyaw;
        std::cout << "  Upside-down MV4S roof stability (8s): upY=" << a->GetUp().y
                  << ", dyaw=" << (dyaw * 57.2958f) << "deg, speed=" << a->GetSpeedKmh() << " km/h\n";
        assert(a->GetUp().y < -0.8f);
        assert(dyaw < 0.12f); // < ~7 deg over 8s (was spinning 250+ deg before fix!)
        assert(a->GetSpeedKmh() < 0.35f);
    }

    std::cout << "ALL LEVEL B INTEGRATION TESTS PASSED.\n";
    return 0;
}

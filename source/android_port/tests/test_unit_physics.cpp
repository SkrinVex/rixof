#include "RoRActor.h"
#include "RoRWorld.h"
#include "Collisions.h"
#include "Differentials.h"
#include "Engine.h"

#include <cassert>
#include <cmath>
#include <iostream>
#include <string>

using namespace Ogre;
using namespace RoR;

static bool approxEqual(float a, float b, float eps = 1e-3f)
{
    return std::fabs(a - b) <= eps;
}

static void test_hookes_law_and_damping()
{
    // 2-node beam stretched by 0.1m with spring k=10000, damp d=500
    Actor actor;
    const std::string truck =
        "UnitTestBeam\n"
        "globals\n100.0, 0.0, test\n"
        "set_beam_defaults 10000.0, 500.0, 400000.0, 1000000.0, 0.05\n"
        "nodes\n"
        "0, 0.0, 10.0, 0.0, n\n"
        "1, 1.0, 10.0, 0.0, n\n"
        "beams\n"
        "0, 1\n"
        "fixes\n"
        "0\n"
        "end\n";

    assert(actor.LoadFromTruckText(truck, "unit_beam.truck", Vector3(512.0f, 0.0f, 512.0f)));
    assert(actor.ar_num_nodes == 2);
    assert(actor.ar_num_beams == 1);
    assert(approxEqual(actor.ar_beams[0].refL, 1.0f, 1e-4f));

    // Stretch node 1 by +0.1m along +X (dis = p1 - p2 = (-1.1, 0, 0)), relative velocity +2.0 m/s away
    actor.ar_nodes[1].RelPosition.x += 0.1f;
    actor.ar_nodes[1].AbsPosition = actor.ar_origin + actor.ar_nodes[1].RelPosition;
    actor.ar_nodes[1].Velocity = Vector3(2.0f, 0.0f, 0.0f);
    actor.ar_nodes[0].Forces = Vector3::ZERO;
    actor.ar_nodes[1].Forces = Vector3::ZERO;

    // Step with zero gravity and no collisions
    actor.ar_disable_aerodyn_turbulent_drag = true;
    actor.StepPhysics(nullptr, 0.0f, true, 1);

    // CalcBeams runs AFTER CalcNodes:
    // At CalcNodes: node 1 advances by v*dt = 2.0 * 0.0005 = 0.001m -> length = 1.101m, diff = +0.101m
    // dis = (-1.101, 0, 0), v_rate = (0 - (2,0,0)) . (-1.101,0,0)/1.101 = +2.0
    // slen = -10000 * 0.101 - 500 * 2.0 = -1010 - 1000 = -2010 N
    // f on p1 = (-1,0,0)*(-2010) = (+2010,0,0); f on p2 = (-2010,0,0)
    assert(actor.ar_beams[0].stress < -1950.0f && actor.ar_beams[0].stress > -2050.0f);
    assert(actor.ar_nodes[1].Forces.x < -1950.0f);
    std::cout << "[PASS] test_hookes_law_and_damping\n";
}

static void test_fixed_dt_stability()
{
    // 3D tetrahedron/cube box dropped onto ground from 1.5m height for 10,000 steps (5.0 seconds at 2000Hz)
    const std::string cubeTruck =
        "DropCube\n"
        "globals\n500.0, 0.0, test\n"
        "set_beam_defaults 800000.0, 12000.0, 400000.0, 1000000.0, 0.05\n"
        "nodes\n"
        "0, 0.0, 0.0, 0.0, n\n"
        "1, 1.0, 0.0, 0.0, n\n"
        "2, 0.0, 0.0, 1.0, n\n"
        "3, 1.0, 0.0, 1.0, n\n"
        "4, 0.0, 1.0, 0.0, n\n"
        "5, 1.0, 1.0, 0.0, n\n"
        "6, 0.0, 1.0, 1.0, n\n"
        "7, 1.0, 1.0, 1.0, n\n"
        "beams\n"
        "0,1\n1,3\n3,2\n2,0\n"
        "4,5\n5,7\n7,6\n6,4\n"
        "0,4\n1,5\n2,6\n3,7\n"
        "0,3\n1,2\n4,7\n5,6\n"
        "0,5\n1,4\n1,7\n3,5\n3,6\n2,7\n2,4\n0,6\n"
        "0,7\n1,6\n2,5\n3,4\n"
        "end\n";

    RoRWorld world;
    assert(world.Initialize("", "", ""));
    assert(world.LoadVehicleFromText(cubeTruck, "cube.truck", Vector3(0.0f, 1.5f, 0.0f)));
    world.StepExactSubsteps(10000);

    Actor* a = world.GetActor();
    assert(a != nullptr);
    for (int i = 0; i < a->ar_num_nodes; ++i)
    {
        assert(!std::isnan(a->ar_nodes[i].AbsPosition.x));
        assert(!std::isnan(a->ar_nodes[i].AbsPosition.y));
        assert(!std::isnan(a->ar_nodes[i].AbsPosition.z));
        assert(a->ar_nodes[i].AbsPosition.y > -0.25f && a->ar_nodes[i].AbsPosition.y < 2.0f);
        assert(a->ar_nodes[i].Velocity.length() < 0.25f);
    }
    assert(a->GetBrokenBeamCount() == 0);
    std::cout << "[PASS] test_fixed_dt_stability\n";
}

static void test_beam_plastic_deformation_and_breaking()
{
    // Enable advanced deformation with low thresholds so we can explicitly test compression deformation + tensile break
    const std::string truck =
        "DeformTest\n"
        "globals\n200.0, 0.0, test\n"
        "enable_advanced_deformation\n"
        "set_beam_defaults 100000.0, 500.0, 10000.0, 50000.0, 0.05, tracks/beam, 0.5\n"
        "nodes\n"
        "0, 0.0, 10.0, 0.0, n\n"
        "1, 1.0, 10.0, 0.0, n\n"
        "beams\n"
        "0, 1\n"
        "fixes\n"
        "0\n"
        "end\n";

    Actor actor;
    assert(actor.LoadFromTruckText(truck, "deform.truck", Vector3(512.0f, 0.0f, 512.0f)));
    actor.ar_disable_aerodyn_turbulent_drag = true;

    // Compression exceeding deform (10000 N -> 0.10 m) but below break (50000 N -> 0.50 m):
    // Compress by 0.25 m -> slen = +25000 N > 10000 N
    actor.ar_nodes[1].RelPosition.x = 0.75f;
    actor.ar_nodes[1].AbsPosition = actor.ar_origin + actor.ar_nodes[1].RelPosition;
    actor.StepPhysics(nullptr, 0.0f, true, 1);

    assert(!actor.ar_beams[0].bm_broken);
    assert(actor.ar_beams[0].L < actor.ar_beams[0].refL); // Permanently shortened!

    // Now apply huge extension exceeding strength (50000 N -> 0.50 m): pull to x = 2.0 m
    actor.ar_nodes[1].RelPosition.x = 2.0f;
    actor.ar_nodes[1].AbsPosition = actor.ar_origin + actor.ar_nodes[1].RelPosition;
    actor.StepPhysics(nullptr, 0.0f, true, 1);

    assert(actor.ar_beams[0].bm_broken);
    assert(actor.ar_beams[0].bm_disabled);
    assert(actor.GetBrokenBeamCount() == 1);
    std::cout << "[PASS] test_beam_plastic_deformation_and_breaking\n";
}

static void test_ground_collision_and_stribeck_friction()
{
    Collisions coll(Vector3(1024.0f, 256.0f, 1024.0f));
    ground_model_t* asphalt = coll.getGroundModelByString("asphalt");
    ground_model_t* mud = coll.getGroundModelByString("mud");
    assert(asphalt != nullptr && mud != nullptr);

    node_t nStatic;
    nStatic.mass = 100.0f;
    nStatic.friction_coef = 1.0f;
    nStatic.Forces = Vector3(100.0f, -980.7f, 0.0f);
    Vector3 fStatic = primitiveCollision(&nStatic, Vector3(0.5f, 0.0f, 0.0f), 100.0f, Vector3::UNIT_Y, PHYSICS_DT, asphalt, 0.005f);
    assert(fStatic.y > 900.0f); // Upward normal reaction
    assert(fStatic.x < 0.0f);   // Friction opposes +X slip

    node_t nSlideAsphalt;
    nSlideAsphalt.mass = 100.0f;
    nSlideAsphalt.friction_coef = 1.0f;
    nSlideAsphalt.Forces = Vector3(0.0f, -980.7f, 0.0f);
    Vector3 fSlideAsp = primitiveCollision(&nSlideAsphalt, Vector3(10.0f, 0.0f, 0.0f), 100.0f, Vector3::UNIT_Y, PHYSICS_DT, asphalt, 0.005f);

    node_t nSlideMud;
    nSlideMud.mass = 100.0f;
    nSlideMud.friction_coef = 1.0f;
    nSlideMud.Forces = Vector3(0.0f, -980.7f, 0.0f);
    Vector3 fSlideMud = primitiveCollision(&nSlideMud, Vector3(10.0f, 0.0f, 0.0f), 100.0f, Vector3::UNIT_Y, PHYSICS_DT, mud, 0.06f);

    // Asphalt sliding friction must greatly exceed mud sliding friction
    assert(std::fabs(fSlideAsp.x) > std::fabs(fSlideMud.x) * 3.0f);
    std::cout << "[PASS] test_ground_collision_and_stribeck_friction\n";
}

static void test_shocks_and_hydros()
{
    const std::string truck =
        "ShockHydroTest\n"
        "globals\n200.0, 0.0, test\n"
        "nodes\n"
        "0, 0.0, 5.0, 0.0, n\n"
        "1, 0.0, 6.0, 0.0, n\n"
        "2, 1.0, 5.0, 0.0, n\n"
        "shocks\n"
        "0, 1, 200000.0, 20000.0, 0.3, 0.3, 1.0\n"
        "hydros\n"
        "0, 2, 0.25, n\n"
        "fixes\n"
        "0\n"
        "end\n";

    Actor actor;
    assert(actor.LoadFromTruckText(truck, "sh.truck", Vector3(512.0f, 0.0f, 512.0f)));
    assert(actor.ar_num_shocks == 1);
    assert(actor.ar_hydros.size() == 1);
    assert(actor.ar_beams[0].bounded == SHOCK1);

    float origHydroL = actor.ar_hydros[0].hb_ref_length;
    actor.SetSteering(1.0f);
    actor.ar_disable_aerodyn_turbulent_drag = true;
    for (int i = 0; i < 400; ++i)
        actor.StepPhysics(nullptr, 0.0f, (i == 399), 400);

    // Steering hydro state > 0 => beam length L = refL * (1 - cstate * 0.25) < origHydroL
    assert(actor.ar_hydro_dir_state > 0.1f);
    assert(actor.ar_beams[1].L < origHydroL * 0.97f);
    std::cout << "[PASS] test_shocks_and_hydros\n";
}

static void test_engine_and_differentials()
{
    Actor dummy;
    dummy.ar_num_nodes = 1;
    dummy.ar_nodes_storage.resize(1);
    dummy.ar_nodes = dummy.ar_nodes_storage.data();

    Engine eng(1000.0f, 5000.0f, 600.0f, 3.5f, 0.0f, {3.0f, 2.0f, 1.2f}, 3.5f, &dummy);
    eng.SetEngineOptions(0.5f, 'c', 6000.0f, 0.2f, 0.5f, 0.2f, 800.0f, 300.0f, 0.1f, 0.0f, 120.0f);
    eng.startEngine();
    assert(eng.isRunning());
    assert(eng.getGear() == 1);

    eng.autoSetAcc(1.0f);
    float wheelRpm = 0.0f;
    for (int i = 0; i < 2000; ++i)
    {
        eng.UpdateEngine(PHYSICS_DT, (i % 40 == 0) ? 1 : 0);
        wheelRpm += (eng.getTorque() / 12.0f) * PHYSICS_DT;
        eng.setWheelSpin(wheelRpm);
    }

    assert(eng.getRPM() > 1500.0f);
    assert(eng.getTorque() > 100.0f);

    // Differential test
    Differential openDiff;
    openDiff.AddDifferentialType(OPEN_DIFF);
    DifferentialData dOpen = {{10.0f, 30.0f}, 0.0f, {0.0f, 0.0f}, 1000.0f, PHYSICS_DT};
    openDiff.CalcAxleTorque(dOpen);
    assert(approxEqual(dOpen.out_torque[0] + dOpen.out_torque[1], 1000.0f, 1e-2f));
    assert(dOpen.out_torque[1] > dOpen.out_torque[0]); // Open diff sends more to faster spinning wheel

    Differential lockedDiff;
    lockedDiff.AddDifferentialType(LOCKED_DIFF);
    DifferentialData dLock = {{10.0f, 12.0f}, 0.0f, {0.0f, 0.0f}, 1000.0f, PHYSICS_DT};
    lockedDiff.CalcAxleTorque(dLock);
    assert(dLock.out_torque[0] > dLock.out_torque[1]); // Locked diff pulls slower wheel forward & slows faster wheel
    std::cout << "[PASS] test_engine_and_differentials\n";
}

int main()
{
    test_hookes_law_and_damping();
    test_fixed_dt_stability();
    test_beam_plastic_deformation_and_breaking();
    test_ground_collision_and_stribeck_friction();
    test_shocks_and_hydros();
    test_engine_and_differentials();
    std::cout << "ALL LEVEL A PHYSICS UNIT TESTS PASSED (6/6).\n";
    return 0;
}

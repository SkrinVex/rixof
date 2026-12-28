#include "RoRActor.h"
#include "RoRWorld.h"
#include "Collisions.h"
#include "Differentials.h"
#include "DynamicCollisions.h"
#include "Engine.h"

#include <algorithm>
#include <cassert>
#include <cmath>
#include <fstream>
#include <iostream>
#include <sstream>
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

static void test_default_beam_damping_matches_upstream()
{
    // Upstream RoR CalcBeams: slen = -k * diff - d * v, no implicit damping correction.
    // Default beam (k=9e6, d=12000) between two FREE minimass nodes (50 kg each): d*dt*invMu = 0.24,
    // well inside the explicit stability range, so the force must match upstream exactly.
    Actor actor;
    const std::string truck =
        "DampParity\n"
        "globals\n100.0, 0.0, test\n"
        "set_beam_defaults 9000000.0, 12000.0, 1000000000.0, 1000000000.0, 0.05\n"
        "nodes\n"
        "0, 0.0, 10.0, 0.0, n\n"
        "1, 1.0, 10.0, 0.0, n\n"
        "beams\n"
        "0, 1\n"
        "end\n";
    assert(actor.LoadFromTruckText(truck, "damp_parity.truck", Vector3(512.0f, 0.0f, 512.0f)));
    assert(actor.ar_num_nodes == 2 && actor.ar_num_beams == 1);
    assert(actor.ar_nodes[0].mass >= 49.9f && actor.ar_nodes[1].mass >= 49.9f);

    actor.ar_nodes[1].Velocity = Vector3(2.0f, 0.0f, 0.0f);
    actor.ar_nodes[0].Velocity = Vector3::ZERO;
    actor.ar_nodes[0].Forces = Vector3::ZERO;
    actor.ar_nodes[1].Forces = Vector3::ZERO;
    actor.ar_disable_aerodyn_turbulent_drag = true;
    actor.StepPhysics(nullptr, 0.0f, true, 1);

    const beam_t& b = actor.ar_beams[0];
    const Vector3 dis = b.p1->RelPosition - b.p2->RelPosition;
    const float diff = dis.length() - b.L;
    const float v = (b.p1->Velocity - b.p2->Velocity).dotProduct(dis) / dis.length();
    const float expected = -b.k * diff - b.d * v;
    const float relErr = std::fabs(b.stress - expected) / std::fabs(expected);
    std::cout << "  default beam stress=" << b.stress << " upstream=" << expected << " relErr=" << relErr << "\n";
    assert(std::fabs(expected) > 20000.0f);
    assert(relErr < 0.002f);
    std::cout << "[PASS] test_default_beam_damping_matches_upstream\n";
}

static void test_light_tyre_nodes_stay_stable_at_2000hz()
{
    // Kurogane K-250 meshwheels2 tyre nodes weigh 0.81 kg with 3.8e6 N/m rim beams: with pure explicit upstream
    // integration a free-floating K-250 rings up from ~7 J to ~27 kJ of internal energy. The per-node beam limiter
    // (SetPhysicsStep at PHYSICS_DT) must keep it decaying.
    std::ifstream ifs(std::string(ROR_ASSETS_DIR) + "/vehicles/kurogane_k250/kurogane_k250_stock.truck");
    std::stringstream ss; ss << ifs.rdbuf();
    Actor a;
    assert(a.LoadFromTruckText(ss.str(), "kurogane_k250_stock.truck", Vector3(512.0f, 100.0f, 512.0f)));
    a.ar_disable_aerodyn_turbulent_drag = true;
    a.SetPhysicsStep(PHYSICS_DT, false, false);
    unsigned seed = 12345;
    for (int i = 0; i < a.ar_num_nodes; ++i)
    {
        seed = seed * 1103515245u + 12345u;
        const float r = static_cast<float>((seed >> 16) & 1023u) / 1023.0f - 0.5f;
        a.ar_nodes[i].Velocity = Vector3(r * 0.2f, -r * 0.1f, r * 0.15f);
    }
    auto internalEnergy = [&]() {
        Vector3 p = Vector3::ZERO; double m = 0.0;
        for (int i = 0; i < a.ar_num_nodes; ++i) { p += a.ar_nodes[i].Velocity * a.ar_nodes[i].mass; m += a.ar_nodes[i].mass; }
        const Vector3 vc = p / static_cast<float>(m);
        double e = 0.0;
        for (int i = 0; i < a.ar_num_nodes; ++i) e += 0.5 * a.ar_nodes[i].mass * (a.ar_nodes[i].Velocity - vc).squaredLength();
        return e;
    };
    const double e0 = internalEnergy();
    double eMax = 0.0;
    for (int s = 0; s < 4000; ++s)
    {
        a.StepPhysics(nullptr, 0.0f, (s % 33) == 0, 1);
        eMax = std::max(eMax, internalEnergy());
    }
    const double e2s = internalEnergy();
    std::cout << "  K-250 free-float internal energy: E0=" << e0 << " Emax=" << eMax << " E(2s)=" << e2s << "\n";
    assert(std::isfinite(e2s) && eMax < 2.0 * e0 && e2s < 0.25 * e0);
    std::cout << "[PASS] test_light_tyre_nodes_stay_stable_at_2000hz\n";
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

static void test_winter_mode_ground_remap()
{
    Collisions coll(Vector3(1024.0f, 256.0f, 1024.0f));
    coll.loadGroundModelsFromText(
        "[asphalt]\nstatic friction coefficient = 1.0\nsliding friction coefficient = 0.8\n"
        "[grass]\nstatic friction coefficient = 0.7\nsliding friction coefficient = 0.5\n"
        "[ice]\nstatic friction coefficient = 0.3\nsliding friction coefficient = 0.2\n"
        "[snow]\nstatic friction coefficient = 0.65\nsliding friction coefficient = 0.4\n"
        "[packed_snow]\nstatic friction coefficient = 0.48\nsliding friction coefficient = 0.32\n");
    ground_model_t* asphalt = coll.getGroundModelByString("asphalt");
    ground_model_t* grass = coll.getGroundModelByString("grass");
    ground_model_t* ice = coll.getGroundModelByString("ice");
    ground_model_t* snow = coll.getGroundModelByString("snow");
    ground_model_t* packed = coll.getGroundModelByString("packed_snow");
    assert(asphalt && grass && ice && snow && packed);

    assert(coll.seasonal(asphalt) == asphalt && coll.seasonal(grass) == grass); // off: untouched
    coll.setWinterMode(true);
    assert(coll.seasonal(asphalt) == packed);   // roads -> rolled snow
    assert(coll.seasonal(grass) == snow);       // open ground -> snow
    assert(coll.seasonal(ice) == ice);          // ice / snow stay
    assert(coll.seasonal(snow) == snow);
    assert(coll.seasonal(nullptr) == nullptr);
    // A reload of the ground models keeps winter on and re-points the remap.
    coll.loadGroundModelsFromText("[asphalt]\nstatic friction coefficient = 1.0\n");
    assert(coll.isWinterMode() && coll.seasonal(coll.getGroundModelByString("asphalt")) == coll.getGroundModelByString("packed_snow"));
    coll.setWinterMode(false);
    assert(coll.seasonal(asphalt) == asphalt);
    std::cout << "[PASS] test_winter_mode_ground_remap\n";
}


namespace {
struct FlatSnowTestTerrain final : public TerrainHeightQuery
{
    float getHeightAt(float, float) const override { return 10.0f; }
    Vector3 getNormalAt(float, float, float) const override { return Vector3::UNIT_Y; }
    std::string getGroundModelNameAt(float, float) const override { return "grass"; }
    bool isFlatTerrain(float& h) const override { h = 10.0f; return true; }
    float getMaxTerrainHeight() const override { return 10.0f; }
};
}

static void test_deep_snow_field()
{
    FlatSnowTestTerrain terrain;
    Collisions coll(Vector3(256.0f, 256.0f, 256.0f));
    coll.loadGroundModelsFromText(
        "[grass]\nstatic friction coefficient = 0.7\n"
        "[snow]\nstatic friction coefficient = 0.65\n"
        "[packed_snow]\nstatic friction coefficient = 0.48\n");
    coll.setTerrainQuery(&terrain);
    coll.setWinterMode(true);
    // A flat "road" mesh 5 cm above the ground over [40,60]^2: no deep snow on it.
    coll.addCollisionTri(Vector3(40, 10.05f, 40), Vector3(60, 10.05f, 40), Vector3(60, 10.05f, 60));
    coll.addCollisionTri(Vector3(40, 10.05f, 40), Vector3(60, 10.05f, 60), Vector3(40, 10.05f, 60));
    coll.buildSnowField(0.3f, 0.0f, 0.0f, 256.0f, 256.0f, false, 0.0f);
    const SnowField& f = coll.snowField();
    assert(f.active());
    const float d0 = f.fresh(150.0f, 150.0f);
    assert(d0 > 0.3f * 0.4f && d0 <= f.maxDepth());
    assert(f.fresh(50.0f, 50.0f) == 0.0f);                     // cleared under the road mesh
    assert(f.fresh(53.0f, 50.0f) == 0.0f);
    assert(f.left(150.0f, 150.0f) == 1.0f);

    // A tyre node moving through the fresh snow: slowed down, packs a rut, reports snow contact.
    node_t n;
    n.mass = 10.0f;
    n.nd_tyre_node = true;
    n.AbsPosition = Vector3(150.0f, 10.0f + d0 * 0.7f, 150.0f);
    n.Velocity = Vector3(5.0f, 0.0f, 0.0f);
    n.Forces = Vector3::ZERO;
    const uint32_t rev = f.revision();
    assert(coll.groundCollisionFast(&n, PHYSICS_DT));               // within the snow pad above the flat ground
    assert(n.Forces.x < 0.0f && std::fabs(n.Forces.y) < 1e-3f);
    assert(f.left(150.0f, 150.0f) < 0.75f && f.revision() != rev);
    assert(n.nd_last_collision_gm == coll.getGroundModelByString("snow"));
    // A body/hub node moving through fresh snow: still gets drag & ploughing forces and packs a rut,
    // but does NOT report hard ground contact (so snow never scratches paint or emits sparks).
    node_t body;
    body.mass = 10.0f;
    body.nd_tyre_node = false;
    body.AbsPosition = Vector3(170.0f, 10.0f + f.fresh(170.0f, 150.0f) * 0.7f, 150.0f);
    body.Velocity = Vector3(8.0f, 0.0f, 0.0f);
    body.Forces = Vector3::ZERO;
    assert(!coll.groundCollisionFast(&body, PHYSICS_DT));
    assert(body.Forces.x < 0.0f && std::fabs(body.Forces.y) < 1e-3f);
    assert(f.left(170.0f, 150.0f) < 0.75f);
    assert(body.nd_last_collision_gm == coll.getGroundModelByString("snow"));
    // Below the packed floor: solid ground pushes it back up.
    n.AbsPosition.y = 10.0f + d0 * SnowField::FLOOR - 0.02f;
    n.Velocity = Vector3::ZERO;
    n.Forces = Vector3(0.0f, -100.0f, 0.0f);   // its weight
    assert(coll.groundCollisionFast(&n, PHYSICS_DT) && n.Forces.y > -1.0f);   // held up
    assert(f.left(150.0f, 150.0f) <= SnowField::FLOOR + 0.01f);   // packed all the way
    // Above the snow: nothing.
    n.AbsPosition.y = 10.0f + f.maxDepth() + 0.1f;
    n.Forces = Vector3::ZERO;
    assert(!coll.groundCollisionFast(&n, PHYSICS_DT) && n.Forces == Vector3::ZERO);
    // Off: plain ground again.
    coll.buildSnowField(0.0f, 0.0f, 0.0f, 256.0f, 256.0f, false, 0.0f);
    assert(!coll.snowField().active());
    n.AbsPosition.y = 10.05f;
    assert(!coll.groundCollisionFast(&n, PHYSICS_DT));
    std::cout << "[PASS] test_deep_snow_field\n";
}


static void test_tyre_compounds()
{
    Collisions coll(Vector3(1024.f, 256.f, 1024.f));
    coll.loadGroundModelsFromText(
        "[asphalt]\nstatic friction coefficient = 1.2\nsliding friction coefficient = 0.75\n"
        "[ice]\nstatic friction coefficient = 0.3\nsliding friction coefficient = 0.2\n"
        "[packed_snow]\nstatic friction coefficient = 0.62\nsliding friction coefficient = 0.45\n");
    ground_model_t* asphalt = coll.getGroundModelByString("asphalt");
    ground_model_t* ice = coll.getGroundModelByString("ice");
    ground_model_t* packed = coll.getGroundModelByString("packed_snow");
    assert(asphalt->winter_class == 0 && ice->winter_class == 3 && packed->winter_class == 2);
    node_t tread;
    tread.nd_tyre_node = true;
    tread.mass = tread.friction_coef = 1.f;
    auto grip = [&](ground_model_t* gm, uint8_t kind) {
        tread.nd_tyre_kind = kind;
        tread.Forces = Vector3(0.f, -2500.f, 0.f);
        return -primitiveCollision(&tread, Vector3(12.f, 0.f, 0.f), 1.f, Vector3::UNIT_Y, PHYSICS_DT, gm, 0.f).x;
    };
    assert(grip(ice, TYRE_STUDDED) > 2.0f * grip(ice, TYRE_STANDARD));
    assert(grip(ice, TYRE_WINTER) > grip(ice, TYRE_STANDARD) && grip(ice, TYRE_WINTER) < grip(ice, TYRE_STUDDED));
    assert(grip(packed, TYRE_STUDDED) > grip(packed, TYRE_STANDARD));
    assert(grip(asphalt, TYRE_STUDDED) < grip(asphalt, TYRE_STANDARD));      // studs lose a little on dry tarmac
    tread.nd_tyre_node = false;                                               // body nodes are not tyres
    assert(grip(ice, TYRE_STUDDED) == grip(ice, TYRE_STANDARD));
    std::cout << "[PASS] test_tyre_compounds\n";
}

static void test_tyre_load_sensitivity()
{
    Collisions coll(Vector3(1024.f, 256.f, 1024.f));
    auto* asphalt = coll.getGroundModelByString("asphalt");
    node_t tread;
    tread.nd_tyre_node = true;
    tread.mass = tread.friction_coef = 1.f;
    tread.nd_tread_load = 2500.f;
    auto hit = [&](float load, float lateral) {
        tread.nd_lateral_speed = lateral;
        tread.Forces = Vector3(0.f, -load, 0.f);
        const Vector3 force = primitiveCollision(&tread, Vector3(12.f, 0.f, 0.f), 1.f,
                                                 Vector3::UNIT_Y, PHYSICS_DT, asphalt, 0.f);
        assert(force.y == load && force.x < 0.f && force.z == 0.f);
        return -force.x;
    };
    const float nominal = hit(2500.f, 6.f);
    const float loaded = hit(5000.f, 6.f);
    const float braking = hit(5000.f, 0.f);
    assert(nominal < loaded && loaded < braking);
    assert(hit(2500.f, 0.f) == nominal);
    assert(hit(5000.f, 1.5f) > loaded && hit(5000.f, 1.5f) < braking);
    assert(hit(10000.f, 6.f) > loaded);
    tread.nd_tread_load = 0.f;
    assert(hit(5000.f, 6.f) == braking);
    tread.nd_tread_load = 2500.f;
    tread.nd_tyre_node = false;
    assert(hit(5000.f, 6.f) == braking);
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

    // Zero wheel speed: 3 units/s of button input minus 1 unit/s of centering.
    assert(std::fabs(actor.ar_hydro_dir_state - 0.4f) < 1e-4f);
    actor.SetSteering(-1.0f);
    actor.StepPhysics(nullptr, 0.0f, true, 1);
    assert(std::fabs(actor.ar_hydro_dir_state - 0.398f) < 1e-4f);

    actor.SetSteering(1.0f, SteerInput::Analog);
    assert(!actor.ar_hydro_speed_coupling_active);
    const float prev = actor.ar_hydro_dir_state;
    actor.StepPhysics(nullptr, 0.0f, true, 1);
    const float diff = 1.0f - prev;
    assert(std::fabs(actor.ar_hydro_dir_state - (prev + 0.005f * std::exp(-diff) * diff)) < 1e-6f);
    actor.SetSteering(0.75f);
    assert(!actor.ar_hydro_speed_coupling_active);
    actor.SetSteering(0.0f);
    assert(actor.ar_hydro_speed_coupling_active);
    for (int i = 0; i < 1000; ++i)
        actor.StepPhysics(nullptr, 0.0f, i == 999, 1000);
    assert(actor.ar_hydro_dir_state == 0.0f);
    assert(actor.ar_steer_input == SteerInput::Keyboard);

    // Touch: 3.4/s toward a held target at rest with no centering, then
    // 2.4/s self-centering on release, snapping to zero.
    actor.SetSteering(1.0f, SteerInput::Touch);
    assert(actor.ar_steer_input == SteerInput::Touch && actor.ar_hydro_speed_coupling_active);
    for (int i = 0; i < 100; ++i)
        actor.StepPhysics(nullptr, 0.0f, i == 99, 100);
    assert(std::fabs(actor.ar_hydro_dir_state - 0.17f) < 1e-3f);
    for (int i = 0; i < 1000; ++i)
        actor.StepPhysics(nullptr, 0.0f, i == 999, 1000);
    assert(actor.ar_hydro_dir_state == 1.0f);
    actor.SetSteering(0.0f, SteerInput::Touch);
    for (int i = 0; i < 100; ++i)
        actor.StepPhysics(nullptr, 0.0f, i == 99, 100);
    assert(std::fabs(actor.ar_hydro_dir_state - 0.88f) < 1e-3f);
    for (int i = 0; i < 1000; ++i)
        actor.StepPhysics(nullptr, 0.0f, i == 999, 1000);
    assert(actor.ar_hydro_dir_state == 0.0f);
    actor.SetSteering(0.5f, SteerInput::Touch);
    assert(actor.ar_steer_input == SteerInput::Analog && !actor.ar_hydro_speed_coupling_active);

    actor.SetSteering(1.0f, SteerInput::Analog);
    actor.SoftReset();
    assert(actor.ar_hydro_speed_coupling_active && actor.ar_hydro_dir_command == 0.0f);
    assert(actor.ar_steer_input == SteerInput::Keyboard);
    actor.ar_tyre_load_sensitivity = true;
    actor.SoftReset();
    assert(actor.ar_tyre_load_sensitivity);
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

    // Semi-auto gearbox mode (manual shifting with auto-clutch) must transfer torque cleanly
    Engine semiEng(1900.0f, 5500.0f, 170.0f, 3.0f, 5.0f, {3.181f, 1.842f, 1.250f}, 4.066f, &dummy);
    semiEng.SetEngineOptions(0.05f, 'c', 350.0f, 0.25f, 0.55f, 0.25f, 800.0f, 300.0f, 0.1f, 0.0f, -1.0f);
    semiEng.startEngine();
    semiEng.setAutoMode(SimGearboxMode::SEMI_AUTO);
    semiEng.shift(1); // 1 -> 2 (timed auto-clutch shift)
    semiEng.autoSetAcc(1.0f);
    float mWheelRpm = 0.0f;
    for (int i = 0; i < 4000; ++i)
    {
        semiEng.UpdateEngine(PHYSICS_DT, (i % 40 == 0) ? 1 : 0);
        mWheelRpm += (semiEng.getTorque() / 20.0f) * PHYSICS_DT;
        semiEng.setWheelSpin(mWheelRpm);
    }
    assert(semiEng.getGear() == 2);
    assert(semiEng.getClutch() > 0.01f);
    assert(semiEng.getTorque() > 100.0f);
    assert(mWheelRpm > 50.0f);

    // Hardcore MANUAL gearbox mode: defaults to neutral while stopped, requires clutch pedal to shift
    Engine manualEng(1900.0f, 5500.0f, 170.0f, 3.0f, 5.0f, {3.181f, 1.842f, 1.250f}, 4.066f, &dummy);
    manualEng.SetEngineOptions(0.05f, 'c', 350.0f, 0.25f, 0.55f, 0.25f, 800.0f, 300.0f, 0.1f, 0.0f, -1.0f);
    manualEng.startEngine();
    manualEng.setAutoMode(SimGearboxMode::MANUAL);
    assert(manualEng.getGear() == 0);
    // Without clutch pressed, shifting out of neutral is blocked
    manualEng.setManualClutch(0.0f);
    manualEng.shift(1);
    assert(manualEng.getGear() == 0);
    // With clutch fully pressed, shifting 0 -> 1 -> 2 succeeds
    manualEng.setManualClutch(1.0f);
    assert(approxEqual(manualEng.getClutch(), 0.0f, 1e-4f));
    manualEng.shift(1);
    manualEng.shift(1);
    assert(manualEng.getGear() == 2);
    manualEng.setManualClutch(0.0f);
    assert(approxEqual(manualEng.getClutch(), 1.0f, 1e-4f));

    // Differential test
    Differential openDiff;
    openDiff.AddDifferentialType(OPEN_DIFF);
    DifferentialData dOpen = {{10.0f, 30.0f}, 0.0f, {0.0f, 0.0f}, 1000.0f, PHYSICS_DT};
    openDiff.CalcAxleTorque(dOpen);
    assert(approxEqual(dOpen.out_torque[0] + dOpen.out_torque[1], 1000.0f, 1e-2f));
    assert(dOpen.out_torque[1] > dOpen.out_torque[0]); // Open diff sends more to faster spinning wheel

    DifferentialData viscous = {{10.f, 12.f}, 0.5f, {0.f, 0.f}, 1000.f, PHYSICS_DT};
    Differential::CalcViscousDiff(viscous);
    assert(viscous.out_torque[0] == 20500.f && viscous.out_torque[1] == -19500.f);
    viscous.speed[1] = viscous.speed[0];
    Differential::CalcViscousDiff(viscous);
    assert(viscous.out_torque[0] == 500.f && viscous.out_torque[1] == 500.f);

    Differential lockedDiff;
    lockedDiff.AddDifferentialType(LOCKED_DIFF);
    DifferentialData dLock = {{10.0f, 12.0f}, 0.0f, {0.0f, 0.0f}, 1000.0f, PHYSICS_DT};
    lockedDiff.CalcAxleTorque(dLock);
    assert(dLock.out_torque[0] > dLock.out_torque[1]); // Locked diff pulls slower wheel forward & slows faster wheel
    std::cout << "[PASS] test_engine_and_differentials\n";
}

static void test_vehicle_mesh_with_second_uv_channel()
{
    std::vector<uint8_t> bytes{'R', 'O', 'R', 'M'};
    auto append = [&](const auto& value) {
        const auto* start = reinterpret_cast<const uint8_t*>(&value);
        bytes.insert(bytes.end(), start, start + sizeof(value));
    };
    append(uint32_t{2}); // Version with two UV channels
    append(uint32_t{0}); // Empty material name
    append(uint32_t{3});
    append(uint32_t{3});
    for (int i = 0; i < 3; ++i)
    {
        const float vertex[] = {float(i), 0, 0, 0, 1, 0, 0, 0, 0.5f, 1.f};
        append(vertex);
    }
    const uint32_t indices[] = {0, 1, 2};
    append(indices);
    std::vector<RawMeshData> surfaces;
    assert(ParseRorMeshMulti(bytes.data(), bytes.size(), surfaces));
    assert(surfaces.size() == 1);
    assert(surfaces[0].positions[2].x == 2.f);
    assert(surfaces[0].uvs2[2].x == 0.5f);
    assert(surfaces[0].indices.back() == 2);
    assert(!ParseRorMeshMulti(bytes.data(), bytes.size() - 1, surfaces));
    assert(surfaces.empty());
}

static void test_static_mesh_colors()
{
    std::vector<uint8_t> bytes;
    auto append = [&](const auto& value) {
        const auto* p = reinterpret_cast<const uint8_t*>(&value);
        bytes.insert(bytes.end(), p, p + sizeof(value));
    };
    bytes.insert(bytes.end(), {'R', 'O', 'R', 'M'});
    append(uint32_t{4});
    append(uint32_t{2});
    for (uint32_t s = 0; s < 2; ++s)
    {
        append(uint32_t{1}); bytes.push_back(static_cast<uint8_t>('a' + s));
        append(uint32_t{3}); append(uint32_t{3});
        for (int i = 0; i < 3; ++i)
        {
            const float vertex[] = {float(i), float(s), 0, 0, 1, 0, 0, 0};
            append(vertex);
        }
        const uint32_t colors[] = {0xff102030u + s, 0xff405060u, 0xff708090u}, indices[] = {0, 1, 2};
        append(colors);
        append(indices);
    }
    std::vector<RawMeshData> surfaces;
    assert(ParseRorMeshMulti(bytes.data(), bytes.size(), surfaces));
    assert(surfaces.size() == 2 && surfaces[1].materialName == "b");
    assert(surfaces[1].colors.size() == 3 && surfaces[1].colors[0] == 0xff102031u && surfaces[1].positions[2].y == 1.f);
    assert(!ParseRorMeshMulti(bytes.data(), bytes.size() - 1, surfaces));
}

/// Boards of a fence: 2.7 cm of wood with two faces.
static void test_thin_board_is_no_magnet()
{
    Collisions yard(Vector3(50, 50, 50));
    const float x0 = 10.f, x1 = 10.027f;
    auto face = [&](float x, bool toMinusX) {
        const Vector3 a(x, 0, 5), b(x, 2, 5), c(x, 0, 15), d(x, 2, 15);
        if (toMinusX) { yard.addCollisionTri(a, c, b); yard.addCollisionTri(b, c, d); }
        else { yard.addCollisionTri(a, b, c); yard.addCollisionTri(b, d, c); }
    };
    face(x0, true);
    face(x1, false);
    const float dt = 0.0005f;
    auto push = [&](node_t& node) {
        node.Forces = Vector3(0, 0, 0);
        yard.nodeCollision(&node, dt);
        return node.Forces;
    };
    for (float side : {-1.f, 1.f})
        for (float away : {0.02f, 0.06f, 0.10f, 0.13f})
        {
            node_t node{};
            node.mass = 20.f; node.friction_coef = 1.f; node.nd_wall = -1;
            node.AbsPosition = Vector3(side < 0.f ? x0 - away : x1 + away, 1.f, 10.f);
            node.Velocity = Vector3(side * 1.0f, 0, 0);         // leaves
            assert(push(node).x * side >= -1e-3f);              // and nothing holds it back
            Vector3 n; float depth = 0.f; ground_model_t* gm = nullptr;
            if (yard.queryPointCollision(node.AbsPosition, 0.2f, n, depth, gm)) assert(n.x * side > 0.7f && depth < 0.2f);
        }
    // Driven against it a node stops, and it gets out the way it came.
    for (float speed : {1.f, 6.f, 15.f})
    {
        node_t node{};
        node.mass = 20.f; node.friction_coef = 1.f; node.nd_wall = -1;
        node.AbsPosition = Vector3(x0 - 0.3f, 1.f, 10.f);
        node.Velocity = Vector3(speed, 0, 0);
        auto run = [&](float force, float seconds) {
            for (float t = 0.f; t < seconds; t += dt)
            {
                const Vector3 f = push(node) + Vector3(force, 0, 0);
                node.Velocity += f * (dt / node.mass);
                node.Velocity.y = node.Velocity.z = 0.f;
                node.AbsPosition += node.Velocity * dt;
            }
        };
        run(4000.f, 0.6f);
        assert(node.AbsPosition.x < x1);
        run(-4000.f, 0.3f);
        assert(node.AbsPosition.x < x0 - 0.2f);
    }
}

static void test_sideways_contact_on_solid_road()
{
    Collisions road(Vector3(50, 50, 50));
    road.addCollisionTri(Vector3(1, 1, 1), Vector3(1, 1, 20), Vector3(20, 1, 1));
    for (float depth : {0.0005f, 0.002f, 0.005f})
    {
        node_t node{};
        node.mass = 10.f;
        node.friction_coef = 1.f;
        node.AbsPosition = Vector3(4, 1.f - depth, 4);
        node.Velocity = Vector3(28, -0.25f, 0);
        node.Forces = Vector3(0, -98.1f, 0);
        const auto expected = node.Forces + primitiveCollision(&node, node.Velocity, node.mass,
            Vector3::UNIT_Y, PHYSICS_DT, road.defaultgm);
        assert(road.nodeCollision(&node, PHYSICS_DT));
        assert(node.Forces.squaredDistance(expected) < 0.01f);
    }
}

static void test_upstream_ror_parity()
{
    // 1. Collision box must NOT inject extra penetration force spike (matches upstream Collisions.cpp:1035, 1069)
    {
        Collisions boxCol(Vector3(50, 50, 50));
        boxCol.addCollisionBox(false, false, Vector3(10, 2, 10), Vector3::ZERO,
            Vector3(-2, -2, -2), Vector3(2, 2, 2), Vector3::ZERO, Vector3(1, 1, 1));
        node_t n{};
        n.mass = 10.0f;
        n.friction_coef = 1.0f;
        n.AbsPosition = Vector3(10.0f, 3.95f, 10.0f); // 5cm inside top face of box (y=4)
        n.Velocity = Vector3(0.0f, -15.0f, 0.0f);
        n.Forces = Vector3::ZERO;
        const Vector3 expected = primitiveCollision(&n, n.Velocity, n.mass, Vector3::UNIT_Y, PHYSICS_DT, boxCol.defaultgm, 0.0f);
        assert(boxCol.nodeCollision(&n, PHYSICS_DT));
        assert(n.Forces.squaredDistance(expected) < 1e-2f);
    }

    // 2. Sub-1kg node mass must integrate with true mass (no 1.0 kg floor in CalcNodes)
    {
        const std::string truck = R"(Sub1KgTest
globals
1.0, 0.0, tracks/trans
minimass
0.7
nodes
0, 0.0, 5.0, 0.0
1, 1.0, 5.0, 0.0
beams
0, 1
end
)";
        Actor a;
        assert(a.LoadFromTruckText(truck, "sub1kg.truck", Vector3::ZERO));
        assert(a.ar_num_nodes == 2);
        assert(a.ar_nodes[0].mass > 0.69f && a.ar_nodes[0].mass < 0.71f);
        a.ar_nodes[0].Forces = Vector3(7.0f, 0.0f, 0.0f);
        a.ar_nodes[1].Forces = Vector3(7.0f, 0.0f, 0.0f);
        a.StepPhysics(nullptr, 0.0f, true, 1);
        // F = 7N on m = 0.7kg -> a = 10 m/s^2 -> dv = 10 * 0.0005 = 0.005 m/s (NOT 0.0035 from 1kg clamp!)
        assert(std::fabs(a.ar_nodes[0].Velocity.x - (7.0f / a.ar_nodes[0].mass) * PHYSICS_DT) < 1e-4f);
    }

    // 3. Unscaled wheel/cinecam breaking, shocks3, wheeldetachers, ropes, wheels2/flexbodywheels 4-ring, cab flags, set_collision_range, submesh_groundmodel
    {
        const std::string truck = R"(ParityRig
globals
1000.0, 0.0, tracks/trans
enable_advanced_deformation
set_collision_range 0.035
submesh_groundmodel asphalt
set_beam_defaults_scale 1.0, 1.0, 0.5, 0.5
set_beam_defaults 500000, 1000, 100000, 200000, 0.05, default, 0.0
nodes
0, 0.0, 1.0, -0.5
1, 0.0, 1.0,  0.5
2, 1.0, 1.0, -0.5
3, 1.0, 1.0,  0.5
4, 2.0, 1.0, -0.5
5, 2.0, 1.0,  0.5
6, 1.0, 2.0,  0.0
beams
0, 1
2, 3
4, 5
0, 2
1, 3
2, 4
3, 5
shocks3
0, 6, 50000, 2000, 0.8, 0.5, 1.5, 45000, 1800, 0.7, 0.4, 1.2, 0.25, 0.35, 1.0, i
ropes
1, 6
cinecam
0.5, 1.5, 0.0, 0, 1, 2, 3, 4, 5, 6, 0, 8000, 800
wheels2
0.22, 0.42, 0.30, 8, 0, 1, 9999, 1, 1, 2, 40.0, 900000, 4000, 250000, 2000, matFace, matBand
flexbodywheels
0.44, 0.24, 0.30, 8, 4, 5, 9999, 1, 0, 2, 40.0, 260000, 2100, 910000, 4100, l, rim.mesh, tire.mesh
wheeldetachers
0, 7
1, 9
submesh
cab
0, 1, 2, c
2, 3, 4, D
end
)";
        Actor a;
        assert(a.LoadFromTruckText(truck, "parity.truck", Vector3::ZERO));
        assert(std::fabs(a.ar_collision_range - 0.035f) < 1e-5f);
        assert(a.ar_submesh_ground_model_name == "asphalt");

        // shocks3 parsed
        assert(a.ar_num_shocks == 1);
        assert(a.ar_beams[a.ar_shocks[0].beamid].bounded == SHOCK3);
        assert(std::fabs(a.ar_shocks[0].splitin - 0.5f) < 1e-5f);
        assert(std::fabs(a.ar_shocks[0].dfastout - 1.2f) < 1e-5f);

        // ropes uses ROPE bounded + un-clamped spring (500000 > 180000)
        bool foundRope = false;
        for (int i = 0; i < a.ar_num_beams; ++i)
        {
            if (a.ar_beams[i].bounded == ROPE && a.ar_beams[i].bm_type == BEAM_HYDRO)
            {
                foundRope = true;
                assert(a.ar_beams[i].k > 400000.0f);
            }
        }
        assert(foundRope);

        // cinecam beams keep UNSCALED breaking_threshold (200000, not 100000)
        bool foundCinecam = false;
        for (int i = 0; i < a.ar_num_beams; ++i)
        {
            if (a.ar_beams[i].p1->nd_cinecam_node || a.ar_beams[i].p2->nd_cinecam_node)
            {
                foundCinecam = true;
                assert(std::fabs(a.ar_beams[i].strength - 200000.0f) < 1.0f);
            }
        }
        assert(foundCinecam);

        // wheels2 & flexbodywheels: 4-ring dual-ring physics + correct radius order + unscaled break
        assert(a.ar_num_wheels == 2);
        assert(std::fabs(a.ar_wheels[0].wh_rim_radius - 0.22f) < 1e-4f);
        assert(std::fabs(a.ar_wheels[0].wh_radius - 0.42f) < 1e-4f);
        assert(a.ar_wheels[0].wh_num_rim_nodes == 16 && a.ar_wheels[0].wh_num_nodes == 16);
        assert(a.ar_wheels[0].wh_rim_nodes[0]->nd_rim_node);
        assert(a.ar_wheels[0].wh_nodes[0]->nd_tyre_node);

        assert(std::fabs(a.ar_wheels[1].wh_rim_radius - 0.24f) < 1e-4f);
        assert(std::fabs(a.ar_wheels[1].wh_radius - 0.44f) < 1e-4f);
        assert(a.ar_wheels[1].wh_num_rim_nodes == 16 && a.ar_wheels[1].wh_num_nodes == 16);
        assert(a.ar_flexbody_defs.size() == 1 && a.ar_flexbody_defs[0].forsetNodes.size() == 32);

        // Wheel beams keep UNSCALED breaking_threshold (200000)
        int wheelBeamsChecked = 0;
        for (int i = 0; i < a.ar_num_beams; ++i)
        {
            if (a.ar_beams[i].p1->nd_tyre_node || a.ar_beams[i].p2->nd_tyre_node ||
                a.ar_beams[i].p1->nd_rim_node || a.ar_beams[i].p2->nd_rim_node)
            {
                assert(std::fabs(a.ar_beams[i].strength - 200000.0f) < 1.0f);
                wheelBeamsChecked++;
            }
        }
        assert(wheelBeamsChecked > 50);

        // wheeldetachers parsed
        assert(a.ar_wheeldetachers.size() == 2);
        assert(a.ar_wheeldetachers[0].wd_wheel_id == 0 && a.ar_wheeldetachers[0].wd_detacher_group == 7);
        assert(a.ar_wheeldetachers[1].wd_wheel_id == 1 && a.ar_wheeldetachers[1].wd_detacher_group == 9);

        // cab flags: only 'c' triangle is collcab, NOT 'D' triangle; nd_contactable set on cab/rim nodes
        assert(a.ar_num_cabs == 2);
        assert(a.ar_num_collcabs == 1);
        assert(a.ar_nodes[0].nd_contactable && a.ar_nodes[1].nd_contactable && a.ar_nodes[2].nd_contactable);
        assert(!a.ar_nodes[6].nd_contactable);
    }

    // 4. Inter-actor BackfaceCollisionTest + adaptive inter_collcabrate + engine/radiator damage progression & reset
    {
        // Test BackfaceCollisionTest: node slightly past thin panel midplane (distance = -0.005)
        // whose 4 neighbors are all on the +Y (front) side must be pushed back toward +Y, NOT through -Y!
        node_t panel[3]{};
        panel[0].AbsPosition = Vector3(0.0f, 0.0f, 0.0f); panel[0].mass = 50.0f; panel[0].pos = 0;
        panel[1].AbsPosition = Vector3(0.0f, 0.0f, 2.0f); panel[1].mass = 50.0f; panel[1].pos = 1;
        panel[2].AbsPosition = Vector3(2.0f, 0.0f, 0.0f); panel[2].mass = 50.0f; panel[2].pos = 2;
        int cabs[3] = {0, 1, 2};
        int collcabs[1] = {0};
        collcab_rate_t rates[1]{};

        node_t carNodes[5]{};
        carNodes[0].AbsPosition = Vector3(0.5f, -0.005f, 0.5f); // slightly past plane
        carNodes[0].Velocity = Vector3(0.0f, -8.0f, 0.0f);
        carNodes[0].mass = 20.0f;
        carNodes[0].nd_contactable = true;
        for (int i = 1; i <= 4; ++i)
        {
            carNodes[i].AbsPosition = Vector3(0.5f, 0.5f + 0.1f * i, 0.5f); // all 4 neighbors on +Y side!
            carNodes[i].mass = 20.0f;
        }
        std::vector<std::vector<int>> conns(5);
        conns[0] = {1, 2, 3, 4};

        AxisAlignedBox boxA(Vector3(-1, -1, -1), Vector3(3, 3, 3));
        ground_model_t gm{};
        gm.va = 3.0f; gm.ms = 1.2f; gm.mc = 0.75f; gm.t2 = 0.01f; gm.vs = 6.0f; gm.alpha = 2.0f; gm.strength = 1.0f;
        ResolveInterActorCollisions(PHYSICS_DT, carNodes, 5, boxA, boxA, 1, collcabs, cabs, panel,
            0.02f, gm, true, true, nullptr, &conns, rates);
        // Must push carNodes[0] UP (+Y) back out of the panel instead of through (-Y)!
        assert(carNodes[0].Forces.y > 1000.0f);
        assert(rates[0].rate == 0);

        // Engine & radiator damage test on Gavril MV4
        const std::string mv4Path = std::string(ROR_ASSETS_DIR) + "/vehicles/gavril_mv4/gavrilmv4.truck";
        std::ifstream ifs(mv4Path);
        if (ifs.good())
        {
            std::ostringstream oss;
            oss << ifs.rdbuf();
            Actor mv4;
            assert(mv4.LoadFromTruckText(oss.str(), "gavrilmv4.truck", Vector3::ZERO));
            assert(!mv4.m_radiator_beams.empty() && !mv4.m_engine_beams.empty() && !mv4.m_fuel_tank_beams.empty());
            assert(mv4.ar_engine_damage == 0.0f && mv4.ar_radiator_damage == 0.0f && mv4.ar_fuel_tank_damage == 0.0f);
            assert(mv4.ar_oil_level == 1.0f && mv4.ar_coolant_level == 1.0f && mv4.ar_fuel_level == 1.0f);
            // Car ('c'): fuel tank must be behind engine bay!
            Vector3 fwd = mv4.GetDirection().normalisedCopy();
            assert(mv4.GetFuelTankPosition().dotProduct(fwd) < mv4.GetEngineBayPosition().dotProduct(fwd) - 0.8f);
            // Break radiator, engine & fuel tank beams -> fluid levels drain + engine stalls!
            for (int bi : mv4.m_radiator_beams) mv4.ar_beams[bi].bm_broken = true;
            for (int bi : mv4.m_engine_beams) mv4.ar_beams[bi].bm_broken = true;
            for (int bi : mv4.m_fuel_tank_beams) mv4.ar_beams[bi].bm_broken = true;
            mv4.UpdateEngineAndRadiatorDamage(0.5f);
            assert(mv4.ar_radiator_damage > 0.9f && mv4.ar_engine_damage > 0.9f && mv4.ar_fuel_tank_damage > 0.9f);
            assert(mv4.ar_oil_level < 1.0f && mv4.ar_coolant_level < 1.0f && mv4.ar_fuel_level < 1.0f);
            assert(mv4.ar_engine && mv4.ar_engine->isEngineDestroyed() && !mv4.ar_engine->isRunning());
            // Destroyed engine must never latch m_starter=1 forever (prevents infinite starter sound loop!)
            mv4.ar_engine->setStarter(true);
            assert(!mv4.ar_engine->isStarterActive());

            // Multiplayer "DM" damage/fluid sync round-trip (crashed -> remote peer -> remote reset!)
            Actor mv4Remote;
            assert(mv4Remote.LoadFromTruckText(oss.str(), "gavrilmv4.truck", Vector3::ZERO));
            mv4Remote.SetNetworked(true);
            auto pktDamaged = mv4.PackNetworkState(1000);
            assert(mv4Remote.PushNetworkState(pktDamaged.data(), pktDamaged.size(), 1000.0));
            mv4Remote.UpdateNetworkInterpolation(1060.0);
            assert(mv4Remote.ar_radiator_damage > 0.9f && mv4Remote.ar_engine_damage > 0.9f && mv4Remote.ar_fuel_tank_damage > 0.9f);
            assert(mv4Remote.ar_oil_level < 1.0f && mv4Remote.ar_coolant_level < 1.0f && mv4Remote.ar_fuel_level < 1.0f);
            assert(mv4Remote.ar_engine && mv4Remote.ar_engine->isEngineDestroyed());

            // SoftReset must cleanly restore engine, radiator & all fluid levels (both local and MP peer!)
            mv4.SoftReset();
            assert(mv4.ar_engine_damage == 0.0f && mv4.ar_radiator_damage == 0.0f && mv4.ar_fuel_tank_damage == 0.0f);
            assert(mv4.ar_oil_level == 1.0f && mv4.ar_coolant_level == 1.0f && mv4.ar_fuel_level == 1.0f);
            assert(mv4.ar_engine && !mv4.ar_engine->isEngineDestroyed() && mv4.ar_engine->isRunning());

            auto pktIntact = mv4.PackNetworkState(2000);
            assert(pktIntact.size() + 12 == pktDamaged.size()); // 0 bytes overhead when intact, 12-byte DM trailer when damaged!
            assert(mv4Remote.PushNetworkState(pktIntact.data(), pktIntact.size(), 2000.0));
            mv4Remote.UpdateNetworkInterpolation(2200.0);
            assert(mv4Remote.ar_engine_damage == 0.0f && mv4Remote.ar_radiator_damage == 0.0f && mv4Remote.ar_fuel_tank_damage == 0.0f);
            assert(mv4Remote.ar_oil_level == 1.0f && mv4Remote.ar_coolant_level == 1.0f && mv4Remote.ar_fuel_level == 1.0f);
            assert(mv4Remote.ar_engine && !mv4Remote.ar_engine->isEngineDestroyed());

            // 1. Thermal config parsing verification
            Actor::LoadThermalConfig("ambient_temp_c = 25.0\nrad_damage_leak_thresh = 0.08\n");
            assert(std::fabs(Actor::s_thermal_cfg.ambient_temp_c - 25.0f) < 0.01f);
            Actor::LoadThermalConfig(""); // restore defaults

            // 2. Sub-threshold tap (no leak) vs mild/severe radiator damage, RPM pump pressure boost, residual pressure decay, & complete drain
            mv4.SoftReset();
            mv4.ar_radiator_damage = 0.12f; // light tap below 0.16 puncture threshold -> zero coolant leak!
            mv4.ar_engine->setRPM(900.0f);
            mv4.ar_engine->setAcc(0.0f);
            for (int k = 0; k < 10; ++k) mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(mv4.ar_coolant_leak_flow == 0.0f);

            mv4.ar_radiator_damage = 0.24f; // mild puncture above 0.16 -> light drip
            for (int k = 0; k < 15; ++k) mv4.UpdateEngineAndRadiatorDamage(0.1f);
            const float flowMildIdle = mv4.ar_coolant_leak_flow;
            assert(flowMildIdle > 0.01f && flowMildIdle < 0.25f);

            mv4.ar_radiator_damage = 0.78f; // severe damage -> strong stream
            for (int k = 0; k < 15; ++k) mv4.UpdateEngineAndRadiatorDamage(0.1f);
            const float flowSevereIdle = mv4.ar_coolant_leak_flow;
            assert(flowSevereIdle > flowMildIdle * 2.5f);

            // Revving engine raises water pump pressure & leak flow!
            mv4.ar_engine->setRPM(5200.0f);
            mv4.ar_engine->setAcc(0.9f);
            for (int k = 0; k < 15; ++k) mv4.UpdateEngineAndRadiatorDamage(0.1f);
            const float flowSevereHighRpm = mv4.ar_coolant_leak_flow;
            assert(flowSevereHighRpm > flowSevereIdle * 1.15f);

            // Radiator leak source follows live deformed node positions!
            Vector3 leakPos0, leakDir0, leakPos1, leakDir1;
            mv4.GetRadiatorLeakSource(leakPos0, leakDir0);
            for (int bi : mv4.m_radiator_beams)
            {
                mv4.ar_beams[bi].bm_broken = true;
                mv4.ar_beams[bi].p1->AbsPosition += Vector3(0.45f, 0.25f, 0.0f);
                mv4.ar_beams[bi].p2->AbsPosition += Vector3(0.45f, 0.25f, 0.0f);
            }
            mv4.GetRadiatorLeakSource(leakPos1, leakDir1);
            assert((leakPos1 - leakPos0).length() > 0.30f);

            // Shutting off engine -> residual pressure & residual heat soak decay gradually (NOT instant drop!)
            mv4.SoftReset();
            mv4.ar_radiator_damage = 0.70f;
            mv4.ar_engine_temp_c = 112.0f;
            mv4.ar_engine->setRPM(4800.0f);
            mv4.ar_engine->setAcc(0.9f);
            for (int k = 0; k < 20; ++k) mv4.UpdateEngineAndRadiatorDamage(0.1f);
            const float pBeforeOff = mv4.ar_coolant_pressure;
            const float tBeforeOff = mv4.ar_engine_temp_c;
            mv4.ar_engine->stopEngine();
            mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(mv4.ar_coolant_pressure > pBeforeOff * 0.5f && mv4.ar_coolant_leak_flow > 0.05f); // residual pressure still active!
            assert(mv4.ar_engine_temp_c > tBeforeOff - 1.0f); // residual heat prevents instant drop!
            for (int k = 0; k < 60; ++k) mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(mv4.ar_coolant_pressure < pBeforeOff * 0.65f); // pressure gradually bled off!

            // Complete coolant depletion -> leak stops completely!
            mv4.ar_coolant_level = 0.002f;
            for (int k = 0; k < 10; ++k) mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(mv4.ar_coolant_level <= 0.0001f && mv4.ar_coolant_leak_flow == 0.0f);

            // 3. Critical overheat WITHOUT oil/fuel leak:
            //    - gradually drops power
            //    - accumulates irreversible thermal_wear (DOES NOT heal on cool down!)
            //    - eventually seizes engine
            //    - NEVER automatically catches fire or explodes!
            mv4.SoftReset();
            mv4.ar_radiator_damage = 0.90f;
            mv4.ar_coolant_level = 0.0f;
            mv4.ar_engine_damage = 0.0f;
            mv4.ar_fuel_tank_damage = 0.0f;
            mv4.ar_engine->setAcc(0.85f);
            mv4.ar_engine->setRPM(4600.0f);
            for (int k = 0; k < 80 && mv4.ar_thermal_wear < 0.40f; ++k)
                mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(mv4.ar_engine_temp_c > 120.0f);
            assert(mv4.ar_thermal_wear >= 0.35f && mv4.ar_engine->getDamagePowerScale() < 0.75f);
            assert(mv4.ar_fire_intensity == 0.0f && !mv4.ar_exploded); // NO auto-fire on bare overheat!
            // Cool engine down after partial thermal damage -> wear MUST NOT self-heal!
            const float wearBeforeCool = mv4.ar_thermal_wear;
            const float tempBeforeCool = mv4.ar_engine_temp_c;
            mv4.ar_engine->stopEngine();
            for (int k = 0; k < 250; ++k) mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(mv4.ar_engine_temp_c < tempBeforeCool - 15.0f);
            assert(mv4.ar_thermal_wear >= wearBeforeCool - 1e-4f);
            assert(mv4.ar_engine->getDamagePowerScale() < 0.85f); // damaged engine stays weakened after cooling!
            // Resume driving hot until full thermal seizure — STILL no auto-fire!
            mv4.ar_engine->startEngine();
            mv4.ar_engine->setAcc(1.0f);
            mv4.ar_engine->setRPM(5200.0f);
            for (int k = 0; k < 220 && !mv4.ar_engine_seized; ++k)
                mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(mv4.ar_engine_seized && mv4.ar_engine->isEngineDestroyed());
            assert(mv4.ar_fire_intensity == 0.0f && !mv4.ar_exploded);

            // 4. Engine-only fire with intact fuel tank burns out WITHOUT exploding!
            mv4.SoftReset();
            mv4.ar_fuel_tank_damage = 0.0f;
            mv4.Ignite(1, 0.35f);
            for (int k = 0; k < 220; ++k)
                mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(!mv4.ar_exploded && mv4.ar_fire_intensity == 0.0f && mv4.ar_engine_seized);

            // 5. Progressive oil-starvation seizure (gives player grace window!)
            mv4.SoftReset();
            mv4.ar_oil_level = 0.05f;
            mv4.ar_coolant_level = 0.05f;
            mv4.ar_radiator_damage = 0.85f;
            mv4.ar_engine->setAcc(1.0f);
            mv4.ar_engine->setRPM(5200.0f);
            mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(mv4.ar_oil_pressure_low);
            assert(!mv4.ar_engine_seized);
            for (int k = 0; k < 45 && !mv4.ar_engine_seized; ++k)
                mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(mv4.ar_engine_seized && mv4.ar_seize_sound_pending && mv4.ar_engine->isEngineDestroyed());

            // 6. Fuel-tank zone fire -> explosion -> MP 12-byte sync + NO independent remote fire!
            mv4.SoftReset();
            mv4.ar_radiator_damage = 0.70f;
            mv4.UpdateEngineAndRadiatorDamage(0.1f);
            auto pktLeak = mv4.PackNetworkState(2500);
            assert(mv4Remote.PushNetworkState(pktLeak.data(), pktLeak.size(), 2500.0));
            mv4Remote.UpdateNetworkInterpolation(2600.0);
            assert(mv4Remote.ar_coolant_leak_flow > 0.05f);
            // Remote peer must NEVER simulate independent fire/overheat when UpdateEngineAndRadiatorDamage is invoked
            mv4Remote.ar_engine_temp_c = 148.0f;
            mv4Remote.ar_fuel_tank_damage = 0.9f;
            mv4Remote.UpdateEngineAndRadiatorDamage(1.0f);
            assert(mv4Remote.ar_fire_intensity == 0.0f && !mv4Remote.ar_exploded);

            mv4.Ignite(2, 0.5f);
            for (int k = 0; k < 60 && !mv4.ar_exploded; ++k)
                mv4.UpdateEngineAndRadiatorDamage(0.1f);
            assert(mv4.ar_exploded && !mv4.ar_explosion_events.empty() && mv4.ar_fire_intensity > 0.5f);
            auto pktExploded = mv4.PackNetworkState(3000);
            assert(mv4Remote.PushNetworkState(pktExploded.data(), pktExploded.size(), 3000.0));
            mv4Remote.UpdateNetworkInterpolation(3200.0);
            assert(mv4Remote.ar_exploded && mv4Remote.ar_engine_seized && mv4Remote.ar_fire_intensity > 0.5f && !mv4Remote.ar_explosion_events.empty());
        }
        // Truck ('t') fuel tank detection check on Scania R560
        const std::string scaniaPath = std::string(ROR_ASSETS_DIR) + "/vehicles/scania_r560/a234UID-ScaniaR560rigid.truck";
        std::ifstream sfs(scaniaPath);
        if (sfs.good())
        {
            std::ostringstream oss;
            oss << sfs.rdbuf();
            Actor scania;
            assert(scania.LoadFromTruckText(oss.str(), "a234UID-ScaniaR560rigid.truck", Vector3::ZERO));
            assert(!scania.m_radiator_beams.empty() && !scania.m_engine_beams.empty() && !scania.m_fuel_tank_beams.empty());
        }
    }
}

static void test_mixed_comma_whitespace_tokenization()
{
    std::cout << "[TEST] Upstream RigDef mixed comma+whitespace tokenization (ETK I-Series trunk parity)...\n";
    const std::string rig =
        "MixedCommaSpaceTest\n"
        "globals\n"
        "4.0, 0.0\n"
        "minimass\n"
        "1.0\n"
        "nodes2\n"
        "0, 0.0, 0.0, 0.0\n"
        "1, 1.0, 0.0, 0.0\n"
        "2, 0.0, 1.0, 0.0\n"
        // Omitted comma between Y and Z (exact pattern from ETK I-Series line 285: `134, 2.020,  0.689   0.296, l 1.2`)
        "134, 2.020,  0.689   0.296, l 1.2\n"
        "beams\n"
        "0, 1\n"
        "1, 2\n"
        "0, 2\n"
        "0, 134\n"
        "1, 134\n"
        "2, 134\n"
        "submesh\n"
        "cab\n"
        // Omitted comma before cab flag `u` (exact pattern from ETK I-Series line 4006: `21,43,37 u`)
        "0,1,2 u\n"
        "end\n";

    Actor a;
    assert(a.LoadFromTruckText(rig, "mixed_sep.truck", Vector3::ZERO));
    assert(a.ar_num_nodes == 4);
    // Node 3 ("134") must have exact Z=0.296 (NOT 0.0!) and parsed `l 1.2` loadweight flags
    assert(std::fabs(a.ar_nodes[3].RelPosition.x - 2.020f) < 1e-4f);
    assert(std::fabs(a.ar_nodes[3].RelPosition.y - 0.689f) < 1e-4f);
    assert(std::fabs(a.ar_nodes[3].RelPosition.z - 0.296f) < 1e-4f);
    assert(a.ar_nodes[3].nd_loaded_mass && a.ar_nodes[3].nd_override_mass);
    assert(a.ar_nodes[3].mass >= 1.15f && a.ar_nodes[3].mass < 50.0f);
    // Cab triangle `0,1,2 u` must parse the `u` (contactable) flag properly
    assert(a.ar_num_cabs == 1);
    assert(a.ar_num_collcabs == 1);
}

static void test_rixof_1_2_physics()
{
    std::cout << "[TEST] Rixof 1.2 physics: Scania thermals, Cruise Control PI, Tyre Puncture, Scratches, Refuel...\n";
    const std::string scaniaPath = std::string(ROR_ASSETS_DIR) + "/vehicles/scania_r560/a234UID-ScaniaR560sidepipe.truck";
    std::ifstream sfs(scaniaPath);
    if (sfs.good())
    {
        std::ostringstream oss;
        oss << sfs.rdbuf();
        Actor scania;
        assert(scania.LoadFromTruckText(oss.str(), "a234UID-ScaniaR560sidepipe.truck", Vector3::ZERO));
        scania.ar_engine->startEngine();

        // 1. Intact Scania R560 under heavy low-speed towing for 120 simulated seconds MUST NOT boil or seize!
        scania.ar_engine->setAcc(1.0f);
        scania.ar_engine->setRPM(1900.0f);
        for (int k = 0; k < 1200; ++k)
            scania.UpdateEngineAndRadiatorDamage(0.1f);
        assert(scania.ar_engine_temp_c >= 80.0f && scania.ar_engine_temp_c < 106.0f);
        assert(scania.ar_coolant_level > 0.98f);
        assert(scania.ar_thermal_wear < 0.01f);
        assert(!scania.ar_engine_seized);
        assert(scania.ar_fuel_level > 0.90f); // 700L diesel endurance!

        // 2. Cruise Control PI: SetThrottle(0.0f) MUST NOT clobber cruise throttle!
        scania.SetCruiseControl(true, 18.0f); // target 18 m/s (~65 km/h) while stationary
        scania.SetThrottle(0.0f);
        scania.ar_engine->setGear(2);
        scania.StepPhysics(nullptr, 0.0f, true, 1);
        assert(scania.ar_cc_enabled && scania.ar_engine->getAcc() > 0.25f);
        scania.SetCruiseControl(false);

        // 3. Tyre Pressure & Physical Puncture / Repair
        scania.SetTyrePressure(75.0f);
        assert(std::fabs(scania.GetTyrePressure() - 75.0f) < 0.5f);
        assert(scania.GetPuncturedWheelCount() == 0);
        scania.PunctureWheel(0);
        for (int k = 0; k < 30; ++k)
            scania.UpdateTyrePressureAndPunctures(0.1f);
        assert(scania.GetPuncturedWheelCount() == 1);
        assert(scania.ar_wheel_punctured[0] && scania.ar_wheel_deflation[0] > 0.90f);
        scania.RepairTyres();
        assert(scania.GetPuncturedWheelCount() == 0);
        assert(!scania.ar_wheel_punctured[0] && scania.ar_wheel_deflation[0] < 0.01f);

        // 4. Procedural Scratches accumulate during sliding ground contact & clear on RepairInPlaceStep/Reset
        for (int i = 0; i < std::min(scania.ar_num_nodes, 20); ++i)
        {
            scania.ar_nodes[i].nd_has_ground_contact = true;
            scania.ar_nodes[i].nd_last_collision_slip = Vector3(8.0f, 0.0f, 1.5f);
            scania.ar_nodes[i].nd_last_collision_force = Vector3(0.0f, 4500.0f, 0.0f);
        }
        for (int k = 0; k < 25; ++k)
            scania.UpdateSurfaceScratches(0.05f);
        float maxScr = 0.0f;
        for (int i = 0; i < scania.ar_num_nodes; ++i)
            maxScr = std::max(maxScr, scania.ar_nodes[i].nd_scrape);
        assert(maxScr > 0.15f);
        scania.SoftReset();
        float maxScrAfter = 0.0f;
        for (int i = 0; i < scania.ar_num_nodes; ++i)
            maxScrAfter = std::max(maxScrAfter, scania.ar_nodes[i].nd_scrape);
        assert(maxScrAfter < 0.001f);

        // 5. Refuel restores empty tank and clears dry-tank stop
        scania.ar_fuel_level = 0.0f;
        scania.UpdateEngineAndRadiatorDamage(0.1f);
        scania.Refuel(0.5f);
        assert(std::fabs(scania.ar_fuel_level - 0.5f) < 0.02f);
        assert(!scania.ar_engine->isEngineDestroyed());
    }
}

static void test_wheel_detacher_groups()
{
    for (const std::string car : {"e36", "f82"})
    {
        const std::string name = "kurogane_" + car;
        std::ifstream file(std::string(ROR_ASSETS_DIR) + "/vehicles/" + name + "/" + name + "_drift.truck");
        std::stringstream text;
        text << file.rdbuf();
        Actor a;
        assert(a.LoadFromTruckText(text.str(), name + "_drift.truck", Vector3(512, 10, 512)));
        a.SetPhysicsStep(PHYSICS_DT, false, false);
        assert(a.tc_mode && a.ar_wheeldetachers.size() == 4);
        a.ToggleTractionControl();
        assert(!a.tc_mode);
        a.ToggleTractionControl();
        assert(a.tc_mode && a.tc_ratio == (car == "e36" ? 1.0f : 1.5f));

        // Force one primary link at a time past its breaking load in the
        // actual solver. A broken follower must not count towards release.
        std::vector<beam_t*> arms;
        beam_t* follower = nullptr;
        for (int i = 0; i < a.ar_num_beams; ++i)
        {
            auto& b = a.ar_beams[i];
            if (b.detacher_group == 13) arms.push_back(&b);
            if (b.detacher_group == -13) follower = &b;
        }
        assert(arms.size() >= 4 && follower);
        follower->bm_broken = follower->bm_disabled = true;
        for (int i = 0; i < 3; ++i)
        {
            auto& b = *arms[i];
            assert(!b.bm_broken && b.strength >= 360000.f);
            b.L += 0.01f;
            b.minmaxposnegstress = b.strength = 1.f;
            a.StepPhysics(nullptr, 0.f, true, 1);
            a.StepPhysics(nullptr, 0.f, true, 1); // include the connectivity check
            assert(b.bm_broken);
            assert(a.ar_wheels[2].wh_is_detached == (i == 2));
            assert(arms.back()->bm_broken == (i == 2));
            assert(!a.ar_wheels[3].wh_is_detached);
        }
        a.SoftReset();
        assert(!a.ar_wheels[2].wh_is_detached && !follower->bm_broken);
        for (auto* b : arms) assert(!b->bm_broken);
    }
    std::cout << "[PASS] test_wheel_detacher_groups\n";
}

int main()
{
    test_wheel_detacher_groups();
    test_vehicle_mesh_with_second_uv_channel();
    test_hookes_law_and_damping();
    test_default_beam_damping_matches_upstream();
    test_light_tyre_nodes_stay_stable_at_2000hz();
    test_fixed_dt_stability();
    test_beam_plastic_deformation_and_breaking();
    test_ground_collision_and_stribeck_friction();
    test_winter_mode_ground_remap();
    test_deep_snow_field();
    test_tyre_compounds();
    test_tyre_load_sensitivity();
    test_static_mesh_colors();
    test_thin_board_is_no_magnet();
    test_sideways_contact_on_solid_road();
    test_shocks_and_hydros();
    test_engine_and_differentials();
    test_upstream_ror_parity();
    test_mixed_comma_whitespace_tokenization();
    test_rixof_1_2_physics();
    std::cout << "ALL LEVEL A PHYSICS UNIT TESTS PASSED.\n";
    return 0;
}

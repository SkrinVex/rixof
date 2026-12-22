#include "RoRActor.h"
#include "RoRWorld.h"
#include "VehicleReplay.h"

#include <atomic>
#include <algorithm>
#include <cassert>
#include <cmath>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <thread>
#include <vector>
#include <cstring>
#include <cstdio>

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

// .truck engine directives that used to be ignored: speedlimiter, cruisecontrol (min speed + autobrake), engturbo.
// Each one is checked against the same car without the line, on the flat pad.
static std::string withDirectives(const std::string& truck, const std::string& extra)
{
    const size_t endPos = truck.rfind("\nend");
    assert(endPos != std::string::npos);
    return truck.substr(0, endPos + 1) + extra + "\n" + truck.substr(endPos + 1);
}

static Actor* spawnOnPad(RoRWorld& world, const std::string& text)
{
    assert(world.LoadVehicleFromText(text, "kurogane_s86_gt.truck", Vector3(55.0f, 0.0f, 30.0f)));
    Actor* a = world.GetActor();
    assert(a && a->ar_engine);
    world.StepExactSubsteps(2000);
    a->SetParkingBrake(false);
    a->SetReverse(false);
    a->SetBrake(0.0f);
    a->SetSteering(0.0f);
    return a;
}

static void verifyEngineDirectives(RoRWorld& world, const std::string& s86)
{
    // --- speedlimiter (m/s, like upstream: compared with wheel speed) ---
    Actor* free = spawnOnPad(world, s86);
    free->SetThrottle(1.0f);
    world.StepExactSubsteps(16000); // 8 s
    const float freeTop = free->GetSpeedMs();
    assert(!free->HasSpeedLimiter());

    Actor* lim = spawnOnPad(world, withDirectives(s86, "speedlimiter 12.5"));
    assert(lim->HasSpeedLimiter() && std::fabs(lim->GetSpeedLimitKmh() - 45.0f) < 0.01f);
    lim->SetThrottle(1.0f);
    float limPeak = 0.0f;
    for (int i = 0; i < 48; ++i) { world.StepExactSubsteps(500); limPeak = std::max(limPeak, lim->GetSpeedMs()); }
    const float limTop = lim->GetSpeedMs();
    std::cout << "  speedlimiter 12.5 m/s: free=" << freeTop << " m/s, limited=" << limTop << " m/s (peak " << limPeak
              << "), throttle cap=" << lim->ar_engine->getAccLimit() << std::endl;
    assert(freeTop > 15.0f);                       // the car is clearly faster without it
    // Holds the limit (12 s). The adaptive automatic (upstream) upshifts at the part throttle the limiter
    // leaves, and the clutch re-engaging gives a short overshoot of under 2 m/s, then it settles again.
    assert(std::fabs(limTop - 12.5f) < 1.0f);
    assert(limPeak < 12.5f + 2.2f);
    // Below the limit the cap lifts again at once (does not stick after the speed drops).
    lim->SetThrottle(0.0f);
    lim->SetBrake(1.0f);
    world.StepExactSubsteps(8000);
    lim->SetBrake(0.0f);
    lim->SetThrottle(1.0f);
    world.StepExactSubsteps(20);
    assert(lim->GetSpeedMs() < 6.0f && lim->ar_engine->getAccLimit() > 0.99f);
    const auto* slc = lim->ar_compat.Find("speedlimiter");
    assert(slc && slc->status == CompatStatus::Supported);

    // --- cruisecontrol <min speed>, <autobrake> ---
    // Default (no directive): engages at >= 30 km/h, never brakes.
    Actor* cc0 = spawnOnPad(world, s86);
    cc0->SetThrottle(0.5f);
    world.StepExactSubsteps(1200);
    cc0->SetThrottle(0.0f);
    cc0->SetCruiseControl(true);
    assert(cc0->IsCruiseControlActive() && cc0->ar_cc_target_speed_ms >= 8.3f);
    cc0->SetCruiseControl(true, 3.0f);
    assert(cc0->ar_cc_target_speed_ms > 5.5f); // clamped to the 20 km/h default floor

    Actor* cc = spawnOnPad(world, withDirectives(s86, "cruisecontrol 2.0, 1"));
    assert(cc->ar_cc_has_directive && cc->ar_cc_can_brake && std::fabs(cc->CruiseMinSpeedMs() - 2.0f) < 1e-4f);
    cc->SetThrottle(1.0f);
    world.StepExactSubsteps(8000); // ~4 s of full throttle
    const float fast = cc->GetSpeedMs();
    cc->SetThrottle(0.0f);
    cc->SetCruiseControl(true, 4.0f);
    assert(cc->IsCruiseControlActive() && std::fabs(cc->ar_cc_target_speed_ms - 4.0f) < 1e-4f);
    float maxCcBrake = 0.0f;
    for (int i = 0; i < 24; ++i) { world.StepExactSubsteps(500); maxCcBrake = std::max(maxCcBrake, cc->ar_brake); }
    const float held = cc->GetSpeedMs();
    std::cout << "  cruisecontrol 2.0,1: from " << fast << " m/s to target 4 -> " << held << " m/s, autobrake peak="
              << maxCcBrake << ", still on=" << cc->IsCruiseControlActive() << std::endl;
    assert(fast > 9.0f);
    assert(maxCcBrake > 0.2f);               // autobrake engaged ...
    assert(cc->IsCruiseControlActive());     // ... without cancelling the cruise control
    assert(std::fabs(held - 4.0f) < 1.5f);   // and brought the car down to the set speed
    // The player's own brake still cancels it and the autobrake share is released.
    cc->SetBrake(0.5f);
    world.StepExactSubsteps(4);
    assert(!cc->IsCruiseControlActive());
    cc->SetBrake(0.0f);
    world.StepExactSubsteps(4);
    assert(cc->ar_brake == 0.0f);
    const auto* ccc = cc->ar_compat.Find("cruisecontrol");
    assert(ccc && ccc->status == CompatStatus::Supported);
    // Same car, autobrake off: no brake from the cruise control.
    Actor* ccNb = spawnOnPad(world, withDirectives(s86, "cruisecontrol 2.0, 0"));
    ccNb->SetThrottle(1.0f);
    world.StepExactSubsteps(8000);
    ccNb->SetThrottle(0.0f);
    ccNb->SetCruiseControl(true, 4.0f);
    float nbBrake = 0.0f;
    for (int i = 0; i < 8; ++i) { world.StepExactSubsteps(500); nbBrake = std::max(nbBrake, ccNb->ar_brake); }
    assert(nbBrake == 0.0f);

    // --- speedlimiter caps the cruise set speed ---
    Actor* ccl = spawnOnPad(world, withDirectives(s86, "speedlimiter 10\ncruisecontrol 2.0, 0"));
    ccl->SetCruiseControl(true, 30.0f);
    assert(std::fabs(ccl->ar_cc_target_speed_ms - 10.0f) < 1e-4f);

    // --- engturbo ---
    // Version 1: param1 = extra torque. The car must pull harder than without it.
    Actor* base = spawnOnPad(world, s86);
    assert(!base->ar_engine->isNewTurbo());
    base->SetThrottle(1.0f);
    world.StepExactSubsteps(5000);
    const float baseSpeed = base->GetSpeedMs();
    Actor* t1 = spawnOnPad(world, withDirectives(s86, "engturbo\n1, 1, 1, 120"));
    assert(t1->ar_engine->isNewTurbo());
    t1->SetThrottle(1.0f);
    world.StepExactSubsteps(5000);
    const float t1Speed = t1->GetSpeedMs();
    const float t1Rpm = t1->ar_engine->getTurboRPM();
    std::cout << "  engturbo v1 (+120 Nm): 2.5 s speed " << baseSpeed << " -> " << t1Speed << " m/s, turbo rpm=" << t1Rpm
              << ", psi=" << t1->ar_engine->getTurboPSI() << std::endl;
    assert(t1Speed > baseSpeed + 0.3f);
    assert(t1Rpm > 1000.0f);
    const auto* etc = t1->ar_compat.Find("engturbo");
    assert(etc && etc->status == CompatStatus::Supported && etc->entries == 1);
    // Version 2: pressure model (max psi, operating rpm, BOV, wastegate). Boost builds under load, is bounded.
    Actor* t2 = spawnOnPad(world, withDirectives(s86, "engturbo\n2, 1, 1, 15, 2500, 1, 5, 1, 12, 0.05"));
    assert(t2->ar_engine->isNewTurbo());
    t2->SetThrottle(1.0f);
    float maxPsi = 0.0f;
    for (int i = 0; i < 10; ++i) { world.StepExactSubsteps(500); maxPsi = std::max(maxPsi, t2->ar_engine->getTurboPSI()); }
    std::cout << "  engturbo v2 (15 psi, wastegate 12): peak psi=" << maxPsi << ", rpm=" << t2->ar_engine->getRPM() << std::endl;
    assert(maxPsi > 2.0f && maxPsi < 16.0f && std::isfinite(maxPsi));
    assert(t2->GetSpeedMs() > baseSpeed * 0.8f);
}

// flares2/flares3 light types, blink delays, 'd' (dashboard-linked) flares, flares3 inertia and the
// dashboard input registry (customdashboardinputs), on the S86 with extra flares appended.
static void verifyFlaresAndDashboard(RoRWorld& world, const std::string& s86)
{
    Actor* plain = spawnOnPad(world, s86);
    const size_t base = plain->ar_flares.size();
    // S86 sets its blinkers to 300 ms: the shared blinker phase follows it
    assert(std::fabs(plain->ar_blinker_half_period - 0.30f) < 1e-4f);

    const std::string extra =
        "customdashboardinputs\n"
        "my_lamp, bool\n"
        "my_gauge, float\n"
        "set_inertia_defaults 0.5, 0.5, linear, linear\n"
        "flares3\n"
        "5, 9, 4, -0.9, 0.5, 0.3, h, -1, 0, 0.3 default\n"        // base+0 high beam
        "5, 9, 4, -0.9, 0.5, 0.3, g, -1, 0, 0.3 default\n"        // base+1 fog
        "5, 9, 4, -0.9, 0.5, 0.3, d, parkingbrake, 0, 0.1 default\n" // base+2
        "5, 9, 4, -0.9, 0.5, 0.3, d, my_lamp, 0, 0.1 default\n"   // base+3 custom input
        "5, 9, 4, -0.9, 0.5, 0.3, d, my_gauge, 0, 0.1 default\n"  // base+4 float input -> never lit
        "5, 9, 4, -0.9, 0.5, 0.3, d, no_such_input, 0, 0.1 default\n" // base+5 invalid -> never lit
        "set_inertia_defaults -1\n"
        "flares2\n"
        "5, 9, 4, -0.9, 0.5, 0.3, b, -1, 200, 0.1 default\n"      // base+6 brake light blinking at 200 ms
        "5, 9, 4, -0.9, 0.5, 0.3, u, 12, 0, 0.1 default\n";      // base+7 legacy parking-brake lamp -> 'd'
    Actor* a = spawnOnPad(world, withDirectives(s86, extra));
    assert(a->ar_flares.size() == base + 8);
    DashboardData& dd = a->ar_dashboard;
    assert(dd.GetLinkIDForName("rpm") == DD_ENGINE_RPM);
    assert(dd.GetLinkIDForName("my_lamp") == DD_MAX);
    assert(dd.GetLinkIDForName("my_gauge") == DD_MAX + 1);
    assert(dd.GetDataType(DD_MAX + 1) == DC_FLOAT);
    assert(dd.RegisterCustomInput("rpm", DC_FLOAT) == -1); // name conflict, like upstream
    assert(a->ar_flares[base + 2].dashLink == DD_PARKINGBRAKE);
    assert(a->ar_flares[base + 3].dashLink == DD_MAX);
    assert(a->ar_flares[base + 4].dashLink == -1);
    assert(a->ar_flares[base + 5].dashLink == -1);
    assert(a->ar_flares[base + 7].type == 'd' && a->ar_flares[base + 7].dashLink == DD_PARKINGBRAKE);
    assert(a->ar_flare_rt[base + 0].usesInertia && !a->ar_flare_rt[base + 6].usesInertia);

    // Dashboard inputs follow the vehicle
    world.StepExactSubsteps(200);
    assert(dd.GetBool(DD_ENGINE_RUNNING) && !dd.GetBool(DD_ENGINE_OFF));
    assert(std::fabs(dd.GetFloat(DD_ENGINE_RPM) - a->ar_engine->getRPM()) < 1.0f);
    assert(dd.GetInt(DD_ENGINE_NUM_GEAR) == a->ar_engine->getNumGears());
    assert(!dd.GetBool(DD_PARKINGBRAKE));

    // flares3 inertia (0.5 s linear): parking brake lamp ramps up, the flares2 copy switches instantly
    a->SetParkingBrake(true);
    world.StepExactSubsteps(100); // 0.05 s
    const float rampUp = a->GetFlareIntensity(base + 2);
    std::cout << "  flares3 inertia: 50 ms after switch-on intensity=" << rampUp
              << ", flares2 copy=" << a->GetFlareIntensity(base + 7) << std::endl;
    assert(dd.GetBool(DD_PARKINGBRAKE));
    assert(rampUp > 0.02f && rampUp < 0.3f);
    assert(a->GetFlareIntensity(base + 7) == 1.0f);
    world.StepExactSubsteps(1200); // 0.6 s
    assert(a->GetFlareIntensity(base + 2) > 0.999f);
    a->SetParkingBrake(false);
    world.StepExactSubsteps(500); // 0.25 s
    const float rampDown = a->GetFlareIntensity(base + 2);
    std::cout << "  flares3 inertia: 250 ms after switch-off intensity=" << rampDown << std::endl;
    assert(rampDown > 0.3f && rampDown < 0.7f);
    assert(a->GetFlareIntensity(base + 7) == 0.0f);
    world.StepExactSubsteps(800);
    assert(a->GetFlareIntensity(base + 2) == 0.0f);

    // Custom dashboard input drives its 'd' flare; float / unknown inputs never light
    dd.SetBool(DD_MAX, true);
    dd.SetFloat(DD_MAX + 1, 5.0f);
    world.StepExactSubsteps(1200);
    assert(a->GetFlareIntensity(base + 3) > 0.999f);
    assert(a->GetFlareIntensity(base + 4) == 0.0f && a->GetFlareIntensity(base + 5) == 0.0f);

    // h = high beam only, g = fog lights
    a->SetHeadlightMode(1);
    world.StepExactSubsteps(1200);
    assert(a->GetFlareIntensity(base + 0) == 0.0f);
    assert(dd.GetBool(DD_HEADLIGHTS) && !dd.GetBool(DD_HIGHBEAMS));
    a->SetHeadlightMode(2);
    a->SetFogLights(true);
    world.StepExactSubsteps(1200);
    assert(a->GetFlareIntensity(base + 0) > 0.999f && a->GetFlareIntensity(base + 1) > 0.999f);
    assert(dd.GetBool(DD_HIGHBEAMS) && dd.GetBool(DD_FOGLIGHTS));

    // Blink delay 200 ms on a brake light: toggles ~every 0.2 s while braking
    a->SetBrake(1.0f);
    int toggles = 0;
    bool last = a->GetFlareIntensity(base + 6) > 0.5f;
    for (int i = 0; i < 100; ++i) // 1 s in 10 ms frames
    {
        world.StepExactSubsteps(20);
        const bool on = a->GetFlareIntensity(base + 6) > 0.5f;
        if (on != last) toggles++;
        last = on;
    }
    std::cout << "  blink 200 ms: " << toggles << " toggles in 1 s" << std::endl;
    assert(toggles >= 4 && toggles <= 6);
    a->SetBrake(0.0f);

    // Blinkers: flare lit state follows the shared phase, dashboard lamp matches the flare
    a->SetBlinkerMode(1);
    int leftOnFrames = 0, mismatches = 0;
    size_t leftIdx = SIZE_MAX;
    for (size_t i = 0; i < base; ++i) if (a->ar_flares[i].type == 'l') { leftIdx = i; break; }
    assert(leftIdx != SIZE_MAX);
    for (int i = 0; i < 120; ++i)
    {
        world.StepExactSubsteps(20);
        const bool on = a->GetFlareIntensity(leftIdx) > 0.5f;
        leftOnFrames += on ? 1 : 0;
        if (on != dd.GetBool(DD_SIGNAL_TURNLEFT)) mismatches++;
    }
    std::cout << "  left blinker lit in " << leftOnFrames << "/120 frames, dashboard mismatches=" << mismatches << std::endl;
    assert(leftOnFrames > 40 && leftOnFrames < 80 && mismatches == 0);
    a->SetBlinkerMode(0);

    // No power -> every lamp dark
    a->SetHeadlightMode(0);
    a->SetFogLights(false);
    world.StepExactSubsteps(1200);
    for (size_t i = 0; i < a->ar_flares.size(); ++i)
    {
        if (a->ar_flares[i].type == 'd') continue; // parking-brake lamps may still be lit
        assert(a->GetFlareIntensity(i) == 0.0f);
    }

    const auto* f3 = a->ar_compat.Find("flares3");
    assert(f3 && f3->status == CompatStatus::Supported);
}

// Animators (upstream: hydro beams driven by vehicle state, Actor::CalcAnimators)
static void verifyAnimators(RoRWorld& world, const std::string& s86)
{
    const std::string extra =
        "set_inertia_defaults -1\n"
        "animators\n"
        "5, 9, 0.5, parking\n"                    // parking brake on -> cstate -1 -> L = ref * 1.5
        "5, 4, -1.0, brakes | shortlimit:0.2\n"   // brake 1 -> factor 0 -> clamped to 1 - 0.2
        "9, 4, 0.3, shifterlin | inv\n"           // gear selector
        "4, 5, 0.1, tacho | bogus\n";             // unknown option is reported
    Actor* a = spawnOnPad(world, withDirectives(s86, extra));
    assert(a->ar_animators.size() == 4);
    const auto& park = a->ar_animators[0];
    const auto& brk = a->ar_animators[1];
    const auto& lin = a->ar_animators[2];
    assert(park.animFlags == ANIM_FLAG_PBRAKE && brk.animFlags == ANIM_FLAG_BRAKE);
    assert(lin.animFlags == ANIM_FLAG_SHIFTER && lin.animParam == 4.0f && a->ar_beams_invisible[lin.beamIndex]);
    assert(std::fabs(brk.shortLimit - 0.2f) < 1e-6f && park.longLimit > 1e5f);
    assert(std::find(a->ar_compat.animatorOptionsMissing.begin(), a->ar_compat.animatorOptionsMissing.end(), "bogus")
           != a->ar_compat.animatorOptionsMissing.end());

    auto ratio = [&](const Actor::AnimatorDef& ad) { return a->ar_beams[ad.beamIndex].L / ad.refLength; };
    world.StepExactSubsteps(200);
    assert(std::fabs(ratio(park) - 1.0f) < 1e-3f); // parking brake released by spawnOnPad
    a->SetParkingBrake(true);
    a->SetBrake(1.0f);
    world.StepExactSubsteps(200);
    std::cout << "  animators: parking ratio=" << ratio(park) << ", brakes(shortlimit 0.2) ratio=" << ratio(brk)
              << ", shifterlin ratio=" << ratio(lin) << std::endl;
    assert(std::fabs(ratio(park) - 1.5f) < 1e-3f);
    assert(std::fabs(ratio(brk) - 0.8f) < 1e-3f);
    // shifterlin: cstate = -(gear + 2) / (numGears + 2), factor = 1 - cstate * 0.3
    const float g = static_cast<float>(a->ar_engine->getGear());
    const float n = static_cast<float>(a->ar_engine->getNumGears());
    assert(std::fabs(ratio(lin) - (1.0f + 0.3f * (g + 2.0f) / (n + 2.0f))) < 1e-3f);
    a->SetParkingBrake(false);
    a->SetBrake(0.0f);
    world.StepExactSubsteps(200);
    assert(std::fabs(ratio(park) - 1.0f) < 1e-3f && std::fabs(ratio(brk) - 1.0f) < 1e-3f);

    // 'particles' (upstream custom particles): parsed, off by default, player toggle
    Actor* p = spawnOnPad(world, withDirectives(s86, "particles\n5, 9, tracks/Dust\n9, 5, tracks/Smoke\n"));
    assert(p->ar_custom_particles.size() == 2);
    assert(p->ar_custom_particles[0].emitterNode == 5 && p->ar_custom_particles[0].referenceNode == 9);
    assert(p->ar_custom_particles[1].systemName == "tracks/Smoke");
    assert(!p->AreCustomParticlesActive());
    p->ToggleCustomParticles();
    assert(p->AreCustomParticlesActive());
    const auto* pc = p->ar_compat.Find("particles");
    assert(pc && pc->status == CompatStatus::Supported && pc->entries == 2);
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

// Small turntable machine: box base, rotator (keys 3/4) turning a plate, command beam (keys 1/2) swinging an arm.
static std::string MiniTurntableTruck(const std::string& extraSections, const std::string& cmdTail, const std::string& rotTail)
{
    return std::string("MiniTurntable\n"
        "globals\n2000, 0, metal\n"
        "set_beam_defaults 2000000, 20000, 1000000, 1000000\n"
        "nodes\n"
        "0, -1.0, 0.3, -1.0\n1, 1.0, 0.3, -1.0\n2, -1.0, 0.3, 1.0\n3, 1.0, 0.3, 1.0\n"
        "4, -1.0, 0.8, -1.0\n5, 1.0, 0.8, -1.0\n6, -1.0, 0.8, 1.0\n7, 1.0, 0.8, 1.0\n"
        "8, 0.0, 0.8, 0.0\n9, 0.0, 1.4, 0.0\n"
        "10, -0.5, 1.0, -0.5\n11, 0.5, 1.0, -0.5\n12, -0.5, 1.0, 0.5\n13, 0.5, 1.0, 0.5\n"
        "14, 1.2, 1.0, 0.0\n"
        "beams\n"
        "0,1\n1,3\n3,2\n2,0\n4,5\n5,7\n7,6\n6,4\n0,4\n1,5\n2,6\n3,7\n0,3\n1,2\n4,7\n5,6\n"
        "0,5\n1,4\n1,7\n3,5\n3,6\n2,7\n2,4\n0,6\n0,7\n1,6\n2,5\n3,4\n"
        "8,4\n8,5\n8,6\n8,7\n8,0\n8,1\n8,2\n8,3\n9,4\n9,5\n9,6\n9,7\n"
        "10,11\n11,13\n13,12\n12,10\n10,13\n11,12\n"
        "10,8\n11,8\n12,8\n13,8\n10,9\n11,9\n12,9\n13,9\n"
        "14,11\n14,13\n")
        + extraSections +
        "commands2\n9, 14, 0.3, 0.3, 0.8, 1.2, 1, 2, n Arm" + cmdTail + "\n"
        "rotators\n8, 9, 4, 5, 7, 6, 10, 11, 13, 12, 1.0, 3, 4" + rotTail + "\n"
        "end\n";
}

static void verifyEnginePrimedCommands(RoRWorld& world)
{
    const std::string engine = "engine\n800, 2500, 1500, 3.5, 3.0, 1.0, 3.0, 2.0, 1.0, -1.0\nengoption\n2.0, t\n";
    struct Res { float armL, rotAngle, rpmDuring, idleRpm; };
    auto run = [&](const std::string& text, bool engineOn) -> Res {
        assert(world.LoadVehicleFromText(text, "mini_turntable.truck", Vector3(70.0f, 0.0f, 30.0f)));
        Actor* a = world.GetActorAt(0);
        assert(a && a->ar_num_rotators == 1);
        if (a->ar_engine) a->SetEngineRunning(engineOn);
        world.StepExactSubsteps(2000);
        assert(a->ar_command_key[2].beams.size() == 1);
        const int bi = a->ar_command_key[2].beams[0].cmb_beam_index;
        const float L0 = a->ar_beams[bi].L;
        const float r0 = a->ar_rotators[0].angle;
        a->SetCommandInput(2, 1.0f);
        a->SetCommandInput(3, 1.0f);
        world.StepExactSubsteps(4000);
        const float rpm = a->ar_engine ? a->ar_engine->getRPM() : 0.0f;
        const float idle = a->ar_engine ? a->ar_engine->getIdleRPM() : 0.0f;
        a->SetCommandInput(2, 0.0f);
        a->SetCommandInput(3, 0.0f);
        world.StepExactSubsteps(200);
        return {a->ar_beams[bi].L - L0, std::fabs(a->ar_rotators[0].angle - r0), rpm, idle};
    };
    // a) engine running at idle (default coupling/needs_engine): engine primes, both move
    const Res on = run(MiniTurntableTruck(engine, "", ""), true);
    // b) engine off: the command (needs_engine default true) and the engine-coupled rotator stay put
    const Res off = run(MiniTurntableTruck(engine, "", ""), false);
    // c) engine off, but command authored with affect_engine=0, needs_engine=false (doors) and rotator with coupling 0
    const Res offFree = run(MiniTurntableTruck(engine, ", 0, 0, /, /, 0, false", ", 0, 0, /, /, 0, false"), false);
    // d) no engine at all: upstream crankfactor=1, hydraulics always ready
    const Res noEng = run(MiniTurntableTruck("", "", ""), false);
    std::cout << "  Engine-primed commands: idle-running arm dL=" << on.armL << " rot=" << on.rotAngle << " rpm=" << on.rpmDuring << "/idle " << on.idleRpm
              << "; engine-off arm dL=" << off.armL << " rot=" << off.rotAngle
              << "; engine-off uncoupled arm dL=" << offFree.armL << " rot=" << offFree.rotAngle
              << "; no-engine arm dL=" << noEng.armL << " rot=" << noEng.rotAngle << std::endl;
    assert(on.armL > 0.1f && on.rotAngle > 1.0f && on.rpmDuring > on.idleRpm * 1.1f);
    assert(std::fabs(off.armL) < 1e-4f && std::fabs(off.rotAngle) < 1e-4f);
    assert(offFree.armL > 0.1f && offFree.rotAngle > 1.0f);
    assert(noEng.armL > 0.1f && noEng.rotAngle > 1.0f);
}

// Small 0.4 m box (a ".load": NOT_DRIVEABLE) used as hook/tie target. `extra` adds lockgroups/ropables.
static std::string MiniBoxLoad(const std::string& extra)
{
    return std::string("MiniBox\n"
        "globals\n100, 0, metal\n"
        "set_beam_defaults 2000000, 20000, 1000000, 1000000\n"
        "nodes\n"
        "0, 0.0, 0.0, 0.0\n1, 0.4, 0.0, 0.0\n2, 0.0, 0.0, 0.4\n3, 0.4, 0.0, 0.4\n"
        "4, 0.0, 0.4, 0.0\n5, 0.4, 0.4, 0.0\n6, 0.0, 0.4, 0.4\n7, 0.4, 0.4, 0.4\n"
        "beams\n"
        "0,1\n1,3\n3,2\n2,0\n4,5\n5,7\n7,6\n6,4\n0,4\n1,5\n2,6\n3,7\n0,3\n1,2\n4,7\n5,6\n"
        "0,5\n1,4\n1,7\n3,5\n3,6\n2,7\n2,4\n0,6\n0,7\n1,6\n2,5\n3,4\n")
        + extra + "end\n";
}

static std::string V3(const Vector3& v) { std::ostringstream o; o << "(" << v.x << "," << v.y << "," << v.z << ")"; return o.str(); }

static void MoveNodeTo(Actor* b, int node, const Vector3& target)
{
    b->TranslateAndRotateInPlace(target - b->ar_nodes[node].AbsPosition, 0.0f, false);
}

// Fleet P2 regression: upstream hook parsing (tokens split on whitespace , : |) and per-hook hookToggle semantics.
static void verifyHookSemantics(RoRWorld& world)
{
    const std::string hooks =
        "hooks\n"
        "14, hookrange: 0.5, speedcoef: 2.0 | hookgroup: -1, lockgroup: 7, shortlimit 0.1\n"
        "13, autolock\n"
        "12, hookgroup -5 timer 2.0\n";
    const std::string truck = MiniTurntableTruck(hooks, "", "");
    auto setup = [&](const std::string& loadExtra) -> std::pair<Actor*, Actor*> {
        assert(world.LoadVehicleFromText(truck, "mini_hooks.truck", Vector3(70.0f, 0.0f, 30.0f)));
        Actor* a = world.GetActorAt(0);
        const int bi = world.SpawnAdditionalVehicleAt(MiniBoxLoad(loadExtra), "mini_box.load", a->GetPosition() + Vector3(0, 0, 8), 0.0f);
        assert(bi == 1);
        Actor* b = world.GetActorAt(bi);
        MoveNodeTo(b, 0, a->ar_nodes[a->ar_hooks[0].node].AbsPosition + Vector3(0.3f, 0.0f, 0.0f));
        return {a, b};
    };

    auto [a, b] = setup("");
    assert(a->ar_hooks.size() == 3);
    const auto& h0 = a->ar_hooks[0];
    const auto& h1 = a->ar_hooks[1];
    const auto& h2 = a->ar_hooks[2];
    std::cout << "  Hooks parse: h0 range=" << h0.lockRange << " speed=" << h0.speedCoef << " group=" << h0.hookGroup
              << " lockgroup=" << h0.lockGroup << " short=" << h0.minLength << "; h1(autolock) group=" << h1.hookGroup
              << "; h2 group=" << h2.hookGroup << " timer=" << h2.timerPreset << std::endl;
    assert(std::fabs(h0.lockRange - 0.5f) < 1e-4f && std::fabs(h0.speedCoef - 2.0f) < 1e-4f);
    assert(h0.hookGroup == -1 && h0.lockGroup == 7 && std::fabs(h0.minLength - 0.1f) < 1e-4f);
    assert(h1.autoLock && h1.hookGroup == -2);          // upstream: autolock hooks in group -1 move to -2
    assert(h2.hookGroup == -5 && std::fabs(h2.timerPreset - 2.0f) < 1e-4f);

    // strict lockgroup: hook lockgroup 7 does not take a node of the default lockgroup
    const int r0 = world.ToggleHooksForActor(0, -1);
    // lockgroup 7 node in range: only hook 0 locks (keyboard toggle skips groups <= -2); second toggle releases it
    auto [a2, b2] = setup("lockgroups\n7, 0\n");
    const int r1 = world.ToggleHooksForActor(0, -1);
    int locks = 0, lockedHook = -1, lockedNode = -1;
    for (const auto& lk : world.GetHookLocks())
        if (lk.state >= 1) { locks++; lockedHook = lk.hookIdx; lockedNode = lk.targetNode; }
    const int r2 = world.ToggleHooksForActor(0, -1);
    int locksAfter = 0;
    for (const auto& lk : world.GetHookLocks()) if (lk.state >= 1) locksAfter++;
    // lockgroup 9999 nodes never accept hooks
    auto [a3, b3] = setup("lockgroups\n9999, 0, 1, 2, 3, 4, 5, 6, 7\n");
    world.GetActorAt(0)->ar_hooks[0].lockGroup = -1;
    const int r3 = world.ToggleHooksForActor(0, -1);
    std::cout << "  Hook toggle: lockgroup mismatch=" << r0 << ", matching lock=" << r1 << " (hook " << lockedHook
              << " -> node " << lockedNode << ", " << locks << " lock), re-toggle=" << r2 << " (" << locksAfter
              << " left), lockgroup 9999=" << r3 << std::endl;
    assert(r0 == 0);
    assert(r1 == 1 && locks == 1 && lockedHook == 0 && lockedNode == 0);
    assert(r2 == -1 && locksAfter == 0);
    assert(r3 == 0);
    (void)a; (void)b; (void)a2; (void)b2; (void)a3; (void)b3;
}

// Fleet P3 regression: spawn height ignores nd_no_ground_contact ('c') nodes (upstream getMinHeight(skip_virtual_nodes)).
static void verifySpawnIgnoresNoContactNodes(RoRWorld& world)
{
    auto contactMinY = [&](const std::string& extra) {
        assert(world.LoadVehicleFromText(MiniTurntableTruck(extra, "", ""), "mini_spawn.truck", Vector3(70.0f, 0.0f, 30.0f)));
        Actor* a = world.GetActorAt(0);
        float m = 1e9f;
        if (!extra.empty()) { assert(a->ar_num_nodes == 16 && a->ar_nodes[15].nd_no_ground_contact); }
        for (int i = 0; i < a->ar_num_nodes; ++i)
            if (!a->ar_nodes[i].nd_no_ground_contact) m = std::min(m, a->ar_nodes[i].AbsPosition.y);
        return m;
    };
    const float plain = contactMinY("");
    // a contact-less node hanging 1.3 m below the chassis (antenna/cable/marker) must not lift the spawn
    const float withC = contactMinY("nodes\n15, 0.0, -1.0, 0.0, c\nbeams\n15, 0\n15, 3\n15, 8\n");
    std::cout << "  Spawn height: contact minY plain=" << plain << " with low 'c' node=" << withC << std::endl;
    assert(std::fabs(withC - plain) < 0.05f);
}

// Fleet P6/P7 regression: upstream tieToggle/CalcTies semantics - ties grab only ropables (nearest free within
// max_reach), min_length is a ratio of max_reach, the rope contracts at auto_shorten_rate and pulls the target in.
static void verifyTieSemantics(RoRWorld& world)
{
    const std::string ties =
        "ties\n"
        "14, 2.0, 0.5, 0.25, 1.0, n, 100000, 1\n"
        "14, 2.0, 0.5, 0.25, 1.0, n, 5000, 2\n";
    const std::string truck = MiniTurntableTruck(ties, "", "");
    assert(world.LoadVehicleFromText(truck, "mini_ties.truck", Vector3(70.0f, 0.0f, 30.0f)));
    Actor* a = world.GetActorAt(0);
    assert(a->ar_ties.size() == 2);
    assert(std::fabs(a->ar_ties[1].maxStress - 5000.0f) < 1.0f); // upstream: no clamp on max_stress
    a->SetParkingBrake(true);
    world.StepExactSubsteps(1000);
    const Vector3 root = a->ar_nodes[a->ar_ties[0].rootNode].AbsPosition;
    Vector3 side = root - a->GetPosition();
    side.y = 0.0f;
    side.normalise();

    // box on the ground beside the root; the ropable is its FAR corner (node 7), all other nodes are nearer
    const int bi = world.SpawnAdditionalVehicleAt(MiniBoxLoad("ropables\n7\n"), "mini_box.load", a->GetPosition() + Vector3(0, 0, 8), 0.0f);
    Actor* b = world.GetActorAt(bi);
    world.StepExactSubsteps(1000);
    Vector3 c(0, 0, 0);
    for (int i = 0; i < b->ar_num_nodes; ++i) c += b->ar_nodes[i].AbsPosition;
    c /= static_cast<float>(b->ar_num_nodes);
    b->TranslateAndRotateInPlace(Vector3(root.x - c.x, 0.0f, root.z - c.z) + side * 1.3f, 0.0f, false);
    // make node 7 the far corner as seen from the root
    float d7 = (b->ar_nodes[7].AbsPosition - root).length();
    float dMin = 1e9f;
    for (int i = 0; i < 7; ++i) dMin = std::min(dMin, (b->ar_nodes[i].AbsPosition - root).length());
    world.StepExactSubsteps(500);
    d7 = (b->ar_nodes[7].AbsPosition - root).length();

    const int tied = world.ToggleTiesForActor(0, 1);
    if (tied != 1) std::cout << "  Ties: toggle returned " << tied << ", ropable distance " << d7 << " ropables=" << b->ar_ropables.size() << std::endl;
    assert(tied == 1);
    const RoRWorld::WorldTether& t = world.GetTethers().back();
    const float startLen = t.restLength;
    std::cout << "  Ties: ropable n7 at " << d7 << " m (other nodes from " << dMin << " m) -> tied node " << t.nodeB
              << ", min=" << t.minLength << " start=" << startLen << " rate=" << t.autoShrinkRate << std::endl;
    assert(t.actorB == bi && t.nodeB == 7);                       // only ropables, never the nearer body nodes
    assert(std::fabs(t.minLength - 0.5f) < 1e-3f);                // 0.25 * max_reach 2.0
    assert(startLen <= 2.0f + 1e-3f && t.tying);
    // Round-trip a contracting tie. A truncated file must leave the live actors untouched.
    const std::vector<RoRWorld::SnapshotVehicle> specs{
        {truck, "mini_ties.truck", ""},
        {MiniBoxLoad("ropables\n7\n"), "mini_box.load", ""}
    };
    b->ar_nodes[7].nd_damaged = true;
    b->ar_nodes[7].nd_scrape = 0.65f;
    const auto saved = world.SaveSnapshot(2);
    assert(!saved.empty());
    auto incomplete = saved;
    incomplete.pop_back();
    assert(!world.RestoreSnapshot(incomplete, specs));
    assert(world.GetActorAt(0) == a && world.GetActorAt(bi) == b && world.GetTethers().size() == 1);
    const auto pos = b->ar_nodes[7].AbsPosition;
    assert(world.LoadVehicleFromText(truck, "mini_ties.truck"));
    assert(world.RestoreSnapshot(saved, specs));
    a = world.GetActorAt(0);
    b = world.GetActorAt(bi);
    assert(b->ar_nodes[7].nd_damaged && b->ar_nodes[7].nd_scrape == 0.65f);
    assert((b->ar_nodes[7].AbsPosition - pos).length() < 0.001f);
    assert(world.GetTethers().size() == 1 && world.GetTethers()[0].tying);
    world.StepExactSubsteps(8000);                                // 4 s at 0.5 m/s
    const RoRWorld::WorldTether& t2 = world.GetTethers().back();
    const float dEnd = (b->ar_nodes[7].AbsPosition - a->ar_nodes[a->ar_ties[0].rootNode].AbsPosition).length();
    std::cout << "  Ties: after 4 s rope L=" << t2.restLength << " node distance " << d7 << " -> " << dEnd
              << " tying=" << t2.tying << std::endl;
    assert(t2.restLength < startLen - 0.25f);                     // auto-shorten pulled the rope in
    assert(dEnd < d7 - 0.4f);                                     // ... and the load came with it
    // toggling again releases; a target with ropables none of which is in reach is not tied at all (no body-node fallback)
    assert(world.ToggleTiesForActor(0, 1) < 0);
    b->TranslateAndRotateInPlace(side * 3.0f, 0.0f, false);
    assert(world.ToggleTiesForActor(0, 1) == 0);
}

// ---------------------------------------------------------------------------------------------------------
// 11. Drift assist (Off / Light / Strong): flat terrain, scripted full throttle + steering, keyboard and touch.
// ---------------------------------------------------------------------------------------------------------
struct DriftRun { int spins = 0; float driftSec = 0.0f, longestSec = 0.0f, maxBeta = 0.0f, minTf = 1.0f, v0 = 0.0f; };

static void SetupFlatDriftWorld(RoRWorld& w, const std::string& gm, const std::string& tq, const std::string& in)
{
    assert(w.Initialize(gm, tq, in));
    std::vector<float> h(4, 0.0f);
    assert(w.LoadCustomTerrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81f, 2, 2, h));
}

// scen 0 = launch: full throttle from standstill for 12 s, no steering (power oversteer on a straight)
// scen 1 = pulses at 70 km/h: 4x (0.6 s full left, 0.4 s release), 2x right, release (flick / touch-style input)
// scen 2 = initiation at 55 km/h: 0.8 s full left, 5 s release, 0.8 s full right, 4 s release
// scen 3 = stress: at 70 km/h hold full left 2.5 s, release 3 s, full right 1 s, release 2.5 s
static DriftRun RunDriftScenario(const std::string& text, const std::string& name, int mode, SteerInput src, int scen,
                                 const std::string& gm, const std::string& tq, const std::string& in, bool callSetter = true,
                                 std::vector<float>* trace = nullptr)
{
    RoRWorld w;
    SetupFlatDriftWorld(w, gm, tq, in);
    assert(w.LoadVehicleFromText(text, name));
    Actor* a = w.GetActor();
    if (callSetter) a->SetDriftMode(mode != 0);
    a->SetParkingBrake(true);
    w.StepExactSubsteps(2000);
    a->SetEngineRunning(true);
    a->SetParkingBrake(false);
    a->SetBrake(0.0f);
    a->SetThrottle(1.0f);
    a->SetSteering(0.0f, src);
    DriftRun r;
    const float vTarget = scen == 0 ? 0.0f : (scen == 2 ? 55.0f : 70.0f);
    for (int t = 0; t < 20000 && a->GetSpeedKmh() < vTarget; t += 20) w.StepExactSubsteps(20);
    r.v0 = a->GetSpeedKmh();
    struct Ph { float steer, sec; };
    std::vector<Ph> ph;
    if (scen == 0) ph = { {0, 12.0f} };
    else if (scen == 1) ph = { {-1, .6f}, {0, .4f}, {-1, .6f}, {0, .4f}, {-1, .6f}, {0, .4f}, {-1, .6f}, {0, .4f}, {1, .6f}, {0, .4f}, {1, .6f}, {0, 1.5f} };
    else if (scen == 2) ph = { {-1, .8f}, {0, 5.0f}, {1, .8f}, {0, 4.0f} };
    else ph = { {-1, 1.0f}, {-1, 1.5f}, {0, 3.0f}, {1, 1.0f}, {0, 2.5f} };
    bool inSpin = false;
    float cur = 0.0f;
    for (const Ph& p : ph)
    {
        a->SetSteering(p.steer, src);
        const int n = int(p.sec * 2000.0f);
        for (int k = 0; k < n; k += 20)
        {
            w.StepExactSubsteps(20);
            const float b = std::fabs(a->GetSlipAngleDeg());
            const float v = a->GetSpeedKmh();
            r.maxBeta = std::max(r.maxBeta, b);
            r.minTf = std::min(r.minTf, a->GetDriftThrottleFactor());
            if (b > 100.0f && !inSpin) { r.spins++; inSpin = true; }
            if (b < 60.0f) inSpin = false;
            if (b >= 15.0f && b <= 45.0f && v > 15.0f) { r.driftSec += 0.01f; cur += 0.01f; r.longestSec = std::max(r.longestSec, cur); }
            else cur = 0.0f;
        }
    }
    if (trace)
        for (int i = 0; i < a->ar_num_nodes; ++i)
        {
            trace->push_back(a->ar_nodes[i].AbsPosition.x);
            trace->push_back(a->ar_nodes[i].AbsPosition.y);
            trace->push_back(a->ar_nodes[i].AbsPosition.z);
            trace->push_back(a->ar_nodes[i].Velocity.x);
        }
    return r;
}

static void verifyReplay(const std::string& assetsDir, const std::string& gm,
                         const std::string& tq, const std::string& in)
{
    RoRWorld world;
    SetupFlatDriftWorld(world, gm, tq, in);
    const std::string name = "kurogane_s86_gt.truck";
    assert(world.LoadVehicleFromText(readFileStr(assetsDir + "/vehicles/kurogane_s86/" + name), name));
    auto& a = *world.GetActor();
    VehicleReplay replay;
    for (int fps : {30, 60, 120}) {
        replay.Clear();
        for (int i = 0; i < fps * 24; ++i) {
            replay.Record(world, 1. / fps);
            if (i % 7 == 0) replay.Record(world, 0, true);
        }
        assert(replay.Duration() > 14.99 && replay.Duration() <= 15);
        assert(replay.Count() <= 303 && replay.Bytes() <= replay.Budget());
    }

    // The player picks the length. The rate stays, memory is bounded, shortening trims the oldest part.
    replay.Clear();
    replay.SetSeconds(300.);
    for (int i = 0; i < 60 * 330; ++i) replay.Record(world, 1. / 60);
    assert(replay.Duration() > 299.9 && replay.Duration() <= 300. && replay.Rate() > 19.9);
    assert(replay.Bytes() <= replay.Budget() && replay.Budget() <= VehicleReplay::MaxBudget);
    std::cout << "Replay 300 s: frames=" << replay.Count() << " MB=" << replay.Bytes() / 1048576. << std::endl;
    replay.Clear();
    assert(replay.Seconds() == 300.);
    for (int i = 0; i < 60 * 120; ++i) replay.Record(world, 1. / 60);
    replay.SetSeconds(90.);
    assert(replay.Duration() > 89.8 && replay.Duration() <= 90.);
    replay.SetSeconds(1e9);
    assert(replay.Seconds() == VehicleReplay::MaxSeconds);
    replay.SetSeconds(0.);
    assert(replay.Seconds() == 15. && replay.Duration() > 14.9 && replay.Duration() <= 15. && replay.Bytes() <= replay.Budget());

    // Two samples half a revolution apart should not flatten the wheel midway.
    replay.Clear();
    auto& wheel = a.ar_wheels[0];
    auto& tyre = *wheel.wh_nodes[0];
    const auto hub = wheel.wh_axis_node_0->AbsPosition;
    const auto radial = tyre.AbsPosition - hub;
    const auto old = tyre.AbsPosition;
    a.ar_beams[0].bm_broken = false;
    tyre.nd_damaged = false;
    replay.Record(world, .05);
    tyre.AbsPosition = hub - radial;
    a.ar_beams[0].bm_broken = true;
    tyre.nd_damaged = true;
    replay.Record(world, .05);
    auto live = world.SaveSnapshot(1);
    int first = -1, last = -1;
    replay.Preview(a, replay.Seek(0.), [&](const auto& pose) {
        first = pose.broken;
        assert((tyre.AbsPosition-old).length() < .001f);
        assert(!tyre.nd_damaged && !a.ar_beams[0].bm_broken);
    });
    replay.Preview(a, replay.Seek(.025), [&](const auto&) {
        assert((tyre.AbsPosition - wheel.wh_axis_node_0->AbsPosition).length() > .85f * radial.length());
    });
    replay.Preview(a, replay.Seek(100.), [&](const auto& pose) {
        last = pose.broken;
        assert(tyre.nd_damaged && a.ar_beams[0].bm_broken);
    });
    assert(first >= 0 && last == first + 1);
    assert(live == world.SaveSnapshot(1));
    replay.Clear();
    assert(!replay.Bytes() && !replay.Count());

    // A full world shares one budget even when every vehicle has the same topology.
    const auto car = readFileStr(assetsDir + "/vehicles/kurogane_s86/" + name);
    for (int i = 1; i < RoRWorld::MAX_WORLD_ACTORS; ++i)
        assert(world.SpawnAdditionalVehicleFromText(car, name) == i);
    for (int i = 0; i < 1200; ++i) {
        replay.Record(world, 1. / 60);
        assert(replay.Bytes() <= replay.Budget());
    }
    assert(replay.VehicleCount() == world.GetActorCount());
    assert(replay.Rate() < 20. && replay.Duration() > 14.99);
    const auto survivor = world.GetActorAt(1)->ar_instance_id;
    assert(world.RemoveVehicleAt(0));
    replay.Prune(world);
    assert(replay.VehicleCount() == world.GetActorCount());
    const auto cursor = replay.Seek(3.);
    assert(cursor.left.Find(*world.GetActorAt(0))->id == survivor);
}

static void verifyHandlingAndParking(const std::string& assetsDir, const std::string& gm,
                                     const std::string& tq, const std::string& in)
{
    const std::string name = "kurogane_s86_gt.truck";
    const auto car = readFileStr(assetsDir + "/vehicles/kurogane_s86/" + name);
    {
        RoRWorld w;
        SetupFlatDriftWorld(w, gm, tq, in);
        assert(w.LoadVehicleFromText(car, name));
        Actor* a = w.GetActor();
        float stock = a->ar_engine->getDiffRatio();
        float first = a->ar_engine->getGearRatio(1);
        a->SetHandling({1.8f, .1f, 4.f, .2f, .65f, 1.2f});
        a->SetHandling(a->GetHandling());
        assert(std::abs(a->ar_engine->getDiffRatio() - stock * 1.2f) < 1e-5f);
        assert(std::abs(a->ar_engine->getGearRatio(1) - first) < 1e-5f);
        assert(a->GetHandling().steeringLock == 1.2f && a->GetHandling().steeringReturn == .5f);
        int fronts = 0;
        for (int i = 0; i < a->ar_num_wheels; ++i) {
            const auto& wheel = a->ar_wheels[i];
            auto hub = (wheel.wh_axis_node_0->AbsPosition + wheel.wh_axis_node_1->AbsPosition) * .5f;
            bool front = (hub - a->GetPosition()).dotProduct(a->GetDirection()) > 0;
            fronts += front;
            assert(wheel.wh_nodes[0]->nd_axle_grip == (front ? 1.3f : .7f));
            assert(std::abs(wheel.wh_brake_scale - (front ? 1.3f : .7f)) < .001f);
        }
        assert(fronts == 2);
        auto legacy = w.SaveSnapshot(1);
        assert(legacy.size() > 124 && legacy.front() == 2);
        // 1.5.3 had no six handling floats after the header, pose and base tuning.
        legacy[0] = 1;
        legacy.erase(legacy.begin() + 100, legacy.begin() + 124);
        assert(w.RestoreSnapshot(legacy, {{car, name, ""}}));
        assert(w.GetActor()->GetHandling().rearGrip == 1.f);
        assert(w.GetActor()->ar_engine->getDiffRatio() == stock);
    }
    auto settle = [&](RoRWorld& w, bool lite) {
        SetupFlatDriftWorld(w, gm, tq, in);
        assert(w.LoadVehicleFromText(car, name));
        assert(w.SpawnAdditionalVehicleAt(car, name, Vector3(2048, 0, 2060), 0) == 1);
        w.SetActiveActor(0);
        w.SetPhysicsDetail(lite);
        for (int i = 0; i < 2; ++i) {
            w.GetActorAt(i)->SetParkingBrake(true);
            w.GetActorAt(i)->SetEngineRunning(false);
        }
        for (int i = 0; i < 240; ++i) w.StepFrame(1.f / 60);
        assert(w.SleepingCount() == 1 && w.GetActorAt(1)->parked.sleeping);
    };
    for (bool lite : {false, true}) {
        RoRWorld w;
        settle(w, lite);
        auto* target = w.GetActorAt(1);
        assert(w.SetNodeGrab(1, 0, target->ar_nodes[0].AbsPosition));
        assert(!target->parked.sleeping);
        w.ClearNodeGrab();
        for (int i = 0; i < 240; ++i) w.StepFrame(1.f / 60);
        assert(target->parked.sleeping);
        w.SetWaterLevel(true, -10.f);
        assert(!target->parked.sleeping);
        for (int i = 0; i < 240; ++i) w.StepFrame(1.f / 60);
        assert(target->parked.sleeping);
        int pin = w.AddWorldPinTether(1, 0, target->ar_nodes[0].AbsPosition + Vector3::UNIT_Y);
        assert(pin > 0);
        for (int i = 0; i < 120; ++i) {
            w.StepFrame(1.f / 60);
            assert(!target->parked.sleeping);
        }
        assert(w.RemoveTether(pin));
        for (int i = 0; i < 240; ++i) w.StepFrame(1.f / 60);
        assert(target->parked.sleeping);
        w.SetActiveActor(1);
        assert(!target->parked.sleeping);
    }
    // Walk up to a sleeping car, open a real commands2 door and enter during travel.
    {
        RoRWorld w;
        settle(w, false);
        auto* van = w.GetActorAt(1);
        assert(van->ToggleInteractivePart("cmd_1"));
        assert(!van->parked.sleeping && van->HasMovingParts());
        const auto& door = van->ar_command_pairs.at(1);
        for (int i = 0; i < 30; ++i) w.StepFrame(1.f / 60);
        const float progress = van->ComputeCommandPairProgress(door);
        assert(progress > .1f && progress < .95f);
        assert(w.SetActiveActor(1));
        assert(van->ComputeCommandPairProgress(door) == progress);
        for (int i = 0; i < 120; ++i) w.StepFrame(1.f / 60);
        assert(van->ComputeCommandPairProgress(door) > .95f);
        assert(w.SetActiveActor(0));
        for (int i = 0; i < 240; ++i) w.StepFrame(1.f / 60);
        assert(van->ComputeCommandPairProgress(door) > .95f);
        assert(van->ToggleInteractivePart("cmd_1"));
        assert(!van->parked.sleeping && van->HasMovingParts());
        for (int i = 0; i < 150; ++i) w.StepFrame(1.f / 60);
        assert(van->ComputeCommandPairProgress(door) < .05f);
    }
    // Same initial positions and velocities. Drop the active vehicle on the roof.
    // The swept bounds must schedule both vehicles for the very first impact.
    auto drop = [&](bool awake) {
        RoRWorld w;
        settle(w, false);
        auto* lead = w.GetActor();
        auto* target = w.GetActorAt(1);
        if (awake) target->WakeParked();
        float roof = -1.e6f, floor = 1.e6f;
        for (int i = 0; i < target->ar_num_nodes; ++i) roof = std::max(roof, target->ar_nodes[i].AbsPosition.y);
        for (int i = 0; i < lead->ar_num_nodes; ++i) floor = std::min(floor, lead->ar_nodes[i].AbsPosition.y);
        float gap = roof - floor;
        auto delta = target->GetPosition() - lead->GetPosition();
        delta.y = gap + .01f;
        // Offset a wheel over the roof instead of straddling the cabin.
        delta.z += .65f;
        delta.x += 1.f;
        lead->TranslateAndRotateInPlace(delta, 0);
        for (int i = 0; i < lead->ar_num_nodes; ++i) lead->ar_nodes[i].Velocity = Vector3(0, -16, 0);
        w.StepFrame(1.f / 60);
        assert(!target->parked.sleeping);
        float peak = 0;
        for (int i = 0; i < target->ar_num_nodes; ++i)
            peak = std::max(peak, target->ar_nodes[i].Velocity.length());
        std::cout << "First impact, awake=" << awake << ", peak=" << peak << std::endl;
        for (int i = 0; i < 6; ++i) w.StepFrame(1.f / 60);
        return std::make_pair(peak, std::make_pair(target->GetBrokenBeamCount(), target->GetDeformedBeamCount()));
    };
    const auto reference = drop(true), impact = drop(false);
    assert(reference.first > 2.f && std::abs(impact.first - reference.first) < .001f);
    assert(reference.second == impact.second);
    assert(impact.second.first + impact.second.second > 0);
    std::cout << "Roof impact broken=" << impact.second.first << " deformed=" << impact.second.second << std::endl;
}

// Drift mode with nothing but on/off keys and full gas: straight ahead stays straight, held steering slides,
// opposite steering transfers, the gas alone keeps the slide open and lifting closes it. Off restores the stock car.
static void verifyDriftMode(const std::string& path, const std::string& gm,
                            const std::string& tq, const std::string& in)
{
    const std::string text = readFileStr(path);
    for (int lite : {0, 1})
    for (auto src : {SteerInput::Keyboard, SteerInput::Analog, SteerInput::Touch})
    {
        RoRWorld w;
        SetupFlatDriftWorld(w, gm, tq, in);
        assert(w.LoadVehicleFromText(text, path));
        w.SetPhysicsDetail(lite);
        auto& car = *w.GetActor();
        std::vector<int> drive;
        for (int i = 0; i < car.ar_num_wheels; ++i) drive.push_back(int(car.ar_wheels[i].wh_propulsed));
        car.SetDriftMode(true);
        assert(car.GetDriftMode());
        car.SetParkingBrake(true);
        w.StepExactSubsteps(2000);
        car.SetEngineRunning(true);
        car.SetParkingBrake(false);
        car.SetBrake(0.f);
        car.SetThrottle(1.f);
        car.SetSteering(0.f, src);
        float straight = 0.f;
        for (int k = 0; k < 2000 && car.GetSpeedKmh() < 65.f; ++k)
        {
            w.StepExactSubsteps(20);
            if (car.GetSpeedKmh() > 15.f) straight = std::max(straight, std::abs(car.GetSlipAngleDeg()));
        }
        assert(car.GetSpeedKmh() >= 65.f && car.IsLitePhysicsActive() == bool(lite));
        float worst = 0.f, left = 0.f, right = 0.f, power = 0.f;
        for (int t = 0; t < 1000; ++t)
        {
            if (t == 700) { power = std::abs(car.GetSlipAngleDeg()); car.SetThrottle(0.f); }
            car.SetSteering(t < 250 ? -1.f : (t < 500 ? 1.f : 0.f), src);
            w.StepExactSubsteps(20);
            const float slip = car.GetSlipAngleDeg();
            assert(std::isfinite(slip));
            worst = std::max(worst, std::abs(slip));
            if (t < 250) left = std::max(left, slip);
            else if (t < 500) right = std::max(right, -slip);
        }
        const float end = std::abs(car.GetSlipAngleDeg());
        std::cout << "Drift mode lite=" << lite << " src=" << int(src) << " straight=" << straight << " left=" << left
                  << " right=" << right << " worst=" << worst << " power=" << power << " lifted=" << end << std::endl;
        assert(straight < 8.f && worst < 75.f && end < (lite ? 15.f : 10.f));
        if (!lite) assert(left > 18.f && right > 18.f && power > 15.f);
        assert(car.GetBrokenBeamCount() == 0);
        car.SetDriftMode(false);
        assert(!car.GetDriftMode() && car.GetDriftSteerCorrection() == 0.f && car.GetDriftThrottleFactor() == 1.f);
        for (int i = 0; i < car.ar_num_wheels; ++i) assert(int(car.ar_wheels[i].wh_propulsed) == drive[i]);
    }
}

static void verifyDrift(const std::string& assetsDir, const std::string& gm, const std::string& tq, const std::string& in)
{
    struct Car { std::string label, path; };
    std::vector<Car> cars;
    const std::string etk = std::string(ROR_DEFAULT_TEST_MODS_DIR) + "/etk-i-series/etki2400tievo.truck";
    if (std::ifstream(etk).good()) cars.push_back({ "ETK I-Series 2400ti Evo (440 Nm RWD)", etk });
    else std::cout << "  Drift mode: SKIP ETK (not found: " << etk << ")\n";
    cars.push_back({ "Kurogane S86 Drift", assetsDir + "/vehicles/kurogane_s86/kurogane_s86_drift.truck" });

    verifyDriftMode(cars.back().path, gm, tq, in);

    // Off is bit-identical: never calling the setter vs SetDriftMode(false) (and querying the slip angle) gives the
    // exact same node state after a scripted drive.
    {
        const std::string text = readFileStr(cars.back().path);
        std::vector<float> ta, tb;
        RunDriftScenario(text, "kurogane_s86_drift.truck", 0, SteerInput::Touch, 1, gm, tq, in, false, &ta);
        RunDriftScenario(text, "kurogane_s86_drift.truck", 0, SteerInput::Touch, 1, gm, tq, in, true, &tb);
        assert(!ta.empty() && ta.size() == tb.size());
        const bool same = std::memcmp(ta.data(), tb.data(), ta.size() * sizeof(float)) == 0;
        std::cout << "  Drift mode off bit-identical to never set (" << ta.size() / 4 << " nodes): " << (same ? "yes" : "NO") << "\n";
        assert(same);
    }

    struct Job { size_t car; int scen, src, mode; DriftRun r; };
    std::vector<Job> jobs;
    for (size_t c = 0; c < cars.size(); ++c)
        for (int scen = 0; scen < 4; ++scen)
            for (int src : { 0, 2 })
                for (int mode = 0; mode < 2; ++mode)
                    jobs.push_back({ c, scen, src, mode, {} });
    std::vector<std::string> texts;
    for (const Car& c : cars) texts.push_back(readFileStr(c.path));
    const unsigned nThreads = std::max(1u, std::min(8u, std::thread::hardware_concurrency()));
    std::vector<std::thread> pool;
    std::atomic<size_t> next{ 0 };
    for (unsigned t = 0; t < nThreads; ++t)
        pool.emplace_back([&]() {
            for (size_t j; (j = next++) < jobs.size();)
            {
                Job& jb = jobs[j];
                jb.r = RunDriftScenario(texts[jb.car], cars[jb.car].path, jb.mode, jb.src == 2 ? SteerInput::Touch : SteerInput::Keyboard,
                                        jb.scen, gm, tq, in);
            }
        });
    for (auto& th : pool) th.join();

    const char* scenNames[] = { "launch 0-12s straight", "pulses @70", "initiation @55", "stress: hold lock @70" };
    const char* modeNames[] = { "Off", "Drift" };
    for (size_t c = 0; c < cars.size(); ++c)
    {
        std::cout << "  Drift mode: " << cars[c].label << "\n";
        std::cout << "    scenario               input     mode    v0   spins  drift15-45  longest  max|b|  minTf\n";
        int offSpins = 0;
        float bestLongest = 0.0f;
        for (const Job& jb : jobs)
        {
            if (jb.car != c) continue;
            char line[256];
            std::snprintf(line, sizeof(line), "    %-22s %-9s %-6s %5.0f %5d %9.2fs %7.2fs %6.0f %6.2f", scenNames[jb.scen],
                          jb.src == 2 ? "touch" : "keyboard", modeNames[jb.mode], jb.r.v0, jb.r.spins, jb.r.driftSec, jb.r.longestSec, jb.r.maxBeta, jb.r.minTf);
            std::cout << line << "\n";
            if (jb.mode == 0) offSpins += jb.r.spins;
            else
            {
                bestLongest = std::max(bestLongest, jb.r.longestSec);
                assert(jb.r.spins == 0);
                if (jb.scen != 0) assert(jb.r.v0 >= 50.0f); // the launch itself no longer spins the car out
            }
        }
        assert(offSpins > 0);       // the stock car spins on the scripted inputs (the test is meaningful)
        assert(bestLongest >= 0.5f); // a 15-45 deg drift lasts, the car isn't just straightened
    }
}

int main()
{
    const std::string assetsDir = ROR_ASSETS_DIR;
    const std::string gmCfg = readFileStr(assetsDir + "/config/ground_models.cfg");
    const std::string tqCfg = readFileStr(assetsDir + "/config/torque_models.cfg");
    const std::string inCfg = readFileStr(assetsDir + "/config/inertia_models.cfg");

    RoRWorld world;
    assert(world.Initialize(gmCfg, tqCfg, inCfg));

    {
        // World capacity includes traffic. The UI limits player vehicles separately.
        RoRWorld cap;
        assert(cap.Initialize(gmCfg, tqCfg, inCfg));
        const std::string s86 = readFileStr(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck");
        assert(cap.LoadVehicleFromText(s86, "kurogane_s86_gt.truck"));
        for (int i = 1; i < RoRWorld::MAX_WORLD_ACTORS; ++i)
            assert(cap.SpawnAdditionalVehicleFromText(s86, "kurogane_s86_gt.truck") == i);
        assert(cap.GetActorCount() == RoRWorld::MAX_WORLD_ACTORS);
        assert(cap.SpawnAdditionalVehicleFromText(s86, "kurogane_s86_gt.truck") == -1);
        cap.StepExactSubsteps(200); // all actors step through the component partition without overflow
        std::cout << "  World actor capacity: " << cap.GetActorCount() << " vehicles spawned, extra actor refused\n";
    }

    // Authentic 2000 Hz stability regression across all Kurogane S86 variants (GT, Drift, Rally AWD):
    // progressive shocks2 & damped meshwheels2 rim defaults stay numerically rock-solid at PHYSICS_DT = 0.5 ms
    // at rest, under full-lock stationary steering, and under powered cornering/drift.
    assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck"));
    Actor* s86Idle = world.GetActor();
    assert(s86Idle != nullptr);
    s86Idle->SetThrottle(0.0f);
    s86Idle->SetBrake(0.0f);
    s86Idle->SetSteering(0.0f);
    s86Idle->SetParkingBrake(false);
    const Vector3 s86Start = s86Idle->GetPosition();
    world.StepExactSubsteps(20000);
    std::cout << "  Idle Kurogane S86 GT 2000Hz FULL: speed=" << s86Idle->GetSpeedMs() << "m/s, moved="
              << (s86Idle->GetPosition() - s86Start).length() << "m, deformed="
              << s86Idle->GetDeformedBeamCount() << "\n";
    assert(s86Idle->GetDeformedBeamCount() == 0);
    assert(s86Idle->GetBrokenBeamCount() == 0);
    assert(s86Idle->GetSpeedMs() < 0.25f);

    // Stationary full-lock steering must not break beams or spin the chassis across all 3 configs.
    for (const char* config : {"kurogane_s86_gt.truck", "kurogane_s86_drift.truck", "kurogane_s86_rally.truck"})
    {
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/kurogane_s86/" + config));
        Actor* steerCar = world.GetActor();
        assert(steerCar && steerCar->ar_engine);
        world.StepExactSubsteps(2000);
        steerCar->SetThrottle(0.0f);
        steerCar->SetBrake(0.0f);
        steerCar->SetParkingBrake(false);
        const float steerRot0 = steerCar->GetRotation();
        steerCar->SetSteering(1.0f);
        world.StepExactSubsteps(2000);
        assert(steerCar->GetBrokenBeamCount() == 0);
        steerCar->SetSteering(-1.0f);
        world.StepExactSubsteps(2000);
        const float steerYawDelta = std::fabs(steerCar->GetRotation() - steerRot0);
        std::cout << "  Stationary " << config << " full-lock steering: yawDelta=" << steerYawDelta
                  << " rad, speed=" << steerCar->GetSpeedMs() << "m/s, deformed="
                  << steerCar->GetDeformedBeamCount() << "\n";
        assert(steerCar->GetDeformedBeamCount() <= 4); // 4 active steering hydro beams only
        assert(steerCar->GetBrokenBeamCount() == 0);
        assert(steerCar->GetSpeedMs() < 0.6f);
        assert(steerYawDelta < 0.15f);
    }

    // Gentle and spirited powered turns/drifts on all Kurogane S86 configs at strict 2000 Hz.
    for (const char* config : {"kurogane_s86_gt.truck", "kurogane_s86_drift.truck", "kurogane_s86_rally.truck"})
    {
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/kurogane_s86/" + config));
        Actor* poweredTurn = world.GetActor();
        assert(poweredTurn && poweredTurn->ar_engine);
        world.StepExactSubsteps(2000);
        poweredTurn->SetBrake(0.0f);
        poweredTurn->SetParkingBrake(false);
        poweredTurn->SetSteering(0.35f);
        poweredTurn->SetThrottle(0.15f);
        world.StepExactSubsteps(6000);
        poweredTurn->SetThrottle(0.55f);
        poweredTurn->SetSteering(-0.65f);
        world.StepExactSubsteps(6000);
        std::cout << "  Powered turn/drift " << config << ": speed=" << poweredTurn->GetSpeedMs()
                  << "m/s, deformed=" << poweredTurn->GetDeformedBeamCount()
                  << ", broken=" << poweredTurn->GetBrokenBeamCount() << "\n";
        assert(poweredTurn->GetBrokenBeamCount() == 0);
    }

    // Locked rear diff on light 22 kg wheels without traction control: upstream's explicit 1e6/1e4 torsion spring used
    // to over-correct every step and shake the car apart at rest (16 broken beams in 0.3 s). Must settle and drive.
    {
        std::string lockedDrift = readFileStr(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_drift.truck");
        const size_t dpos = lockedDrift.find(", d(so)");
        assert(dpos != std::string::npos);
        lockedDrift.replace(dpos, 7, ", d(l)");
        assert(world.LoadVehicleFromText(lockedDrift, "kurogane_s86_drift_locked.truck"));
        Actor* locked = world.GetActor();
        assert(locked && locked->ar_engine && !locked->tc_mode);
        world.StepExactSubsteps(2000);
        assert(locked->GetBrokenBeamCount() == 0);
        assert(locked->GetSpeedMs() < 0.3f);
        locked->SetBrake(0.0f);
        locked->SetParkingBrake(false);
        locked->SetThrottle(1.0f);
        world.StepExactSubsteps(8000);
        std::cout << "  Locked-diff Kurogane S86 Drift: broken=" << locked->GetBrokenBeamCount()
                  << ", 4 s full throttle -> " << locked->GetSpeedKmh() << " km/h\n";
        assert(locked->GetBrokenBeamCount() == 0);
        assert(locked->GetSpeedKmh() > 30.0f);
    }

    {
        std::string rallyDefaultDiff = readFileStr(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_rally.truck");
        for (size_t pos = rallyDefaultDiff.find(", d(so)"); pos != std::string::npos; pos = rallyDefaultDiff.find(", d(so)"))
            rallyDefaultDiff.replace(pos, 7, ", d(ov)");
        verifyTransferCases(world, rallyDefaultDiff);
    }

    // Camera frame keeps its handedness as the physical chassis rolls.
    assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck"));
    auto* heroCar = world.GetActor();
    const float upright = heroCar->GetUp().y;
    Quaternion roll(Degree(180), Vector3::UNIT_X);
    for (int i = 0; i < heroCar->ar_num_nodes; ++i)
        heroCar->ar_nodes[i].RelPosition = roll * heroCar->ar_nodes[i].RelPosition;
    assert(upright > 0.9f && heroCar->GetUp().y < -0.9f);

    // Official CC-BY-4.0 Kurogane S86 variants driving cycles
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck", 8.0f, 10.0f);
    verifyEngineDirectives(world, readFileStr(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck"));
    std::cout << "[PASS] engine directives" << std::endl;
    verifyFlaresAndDashboard(world, readFileStr(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck"));
    std::cout << "[PASS] flares2/flares3 + dashboard inputs" << std::endl;
    verifyAnimators(world, readFileStr(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck"));
    std::cout << "[PASS] animators" << std::endl;
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/kurogane_s86/kurogane_s86_drift.truck", 8.0f, 10.0f);
    verifyVehicleDrivingCycle(world, assetsDir + "/vehicles/kurogane_s86/kurogane_s86_rally.truck", 8.0f, 10.0f);

    // Verify Kurogane S86 fusedrag, TC/ABS parsing, and Manual gearbox launch (brake -> shift up -> gas)
    {
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck", Vector3(55.0f, 0.0f, 30.0f)));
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
        std::cout << "  Kurogane S86 GT 6.0s open-pad AUTO: speed=" << autoSpdKmh << " km/h, gear=" << a->ar_engine->getGear() << "\n";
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
        std::cout << "  Kurogane S86 GT 3.0s MANUAL+CLUTCH gear 2 launch: speed=" << manSpdKmh << " km/h, RPM="
                  << a->ar_engine->getRPM() << ", clutch=" << a->ar_engine->getClutch() << "\n";
        assert(manSpdKmh > 25.0f);
        assert(a->ar_engine->getGear() == 2); // Must NOT auto-shift in MANUAL mode
    }

    // At highway speed both solvers should allow small corrections by key,
    // but an axis at full travel should still reach the hydraulic rate limit.
    for (int detail : {0, 1})
    {
        world.SetPhysicsDetail(detail);
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck",
                                         Vector3(55.0f, 0.0f, 30.0f)));
        Actor* a = world.GetActor();
        world.StepExactSubsteps(2000);
        a->SetParkingBrake(false);
        a->SetThrottle(1.0f);
        world.StepExactSubsteps(12000);
        assert(a->IsLitePhysicsActive() == (detail == 1));
        assert(a->GetSpeedKmh() > 58.0f);
        a->SetSteering(1.0f);
        world.StepExactSubsteps(400);
        const float button = a->ar_hydro_dir_state;
        assert(button > 0.03f && button < 0.17f);
        a->SetSteering(1.0f, SteerInput::Analog);
        world.StepExactSubsteps(400);
        assert(a->ar_hydro_dir_state > 0.65f && a->ar_hydro_dir_state < 1.0f);
        assert(a->GetBrokenBeamCount() == 0);
        // ar_wheel_speed must keep tracking the spinning wheels through the
        // proving-ground ramp jump just ahead (all wheels airborne at ~105 km/h),
        // as upstream RoR does; LITE used to drop airborne wheels and report 0.
        float minWheelSpeedAtSpeed = 1e9f, maxY = 0.0f;
        for (int i = 0; i < 160; ++i)
        {
            world.StepExactSubsteps(10);
            maxY = std::max(maxY, a->GetPosition().y);
            if (a->GetSpeedKmh() > 60.0f)
                minWheelSpeedAtSpeed = std::min(minWheelSpeedAtSpeed, std::fabs(a->ar_wheel_speed));
        }
        std::cout << "  Lock+jump (detail " << detail << "): minWheelSpeed=" << minWheelSpeedAtSpeed
                  << " m/s, maxY=" << maxY << "\n";
        assert(minWheelSpeedAtSpeed > 10.0f);

        // Touch zones are buttons too, but must turn clearly faster than RoR
        // keys at speed and center once released. Fresh run so both inputs
        // start from the same speed and position (the lock above ends after a jump).
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck",
                                         Vector3(55.0f, 0.0f, 30.0f)));
        a = world.GetActor();
        world.StepExactSubsteps(2000);
        a->SetParkingBrake(false);
        a->SetThrottle(1.0f);
        world.StepExactSubsteps(12000);
        assert(a->IsLitePhysicsActive() == (detail == 1));
        assert(a->GetSpeedKmh() > 58.0f);
        a->SetSteering(1.0f, SteerInput::Touch);
        world.StepExactSubsteps(400);
        const float touch = a->ar_hydro_dir_state;
        std::cout << "  Steering 0.2s at speed (detail " << detail << "): keyboard=" << button << " touch=" << touch
                  << " wheelSpeed=" << a->ar_wheel_speed << " kmh=" << a->GetSpeedKmh() << "\n";
        assert(touch > 0.25f && touch > button * 2.0f && touch <= 1.0f);
        a->SetSteering(0.0f, SteerInput::Touch);
        world.StepExactSubsteps(1000);
        assert(a->ar_hydro_dir_state == 0.0f);
        assert(a->GetBrokenBeamCount() == 0);

        if (detail == 0)
        {
            // Tread load sensitivity is opt-in per actor.
            auto maxTreadLoad = [a] {
                float m = 0.0f;
                for (int w = 0; w < a->ar_num_wheels; ++w)
                    for (int j = 0; j < a->ar_wheels[w].wh_num_nodes; ++j)
                        m = std::max(m, a->ar_wheels[w].wh_nodes[j]->nd_tread_load);
                return m;
            };
            assert(!a->ar_tyre_load_sensitivity && a->ar_num_wheels > 0);
            assert(maxTreadLoad() == 0.0f);
            a->ar_tyre_load_sensitivity = true;
            world.StepExactSubsteps(10);
            assert(maxTreadLoad() > 0.0f);
            a->SoftReset();
            assert(a->ar_tyre_load_sensitivity);
            a->ar_tyre_load_sensitivity = false;
            world.StepExactSubsteps(10);
            assert(maxTreadLoad() == 0.0f);
        }
    }
    world.SetPhysicsDetail(0);

    verifyBarrierImpactDeformation(world, assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck");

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
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck", Vector3(55.0f, 0.0f, 30.0f)));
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
        std::cout << "  LITE 120Hz Kurogane S86 GT: speed=" << rigidSpd << " km/h, yawDeg=" << yawDeg << ", upY=" << a->GetUp().y << "\n";
        assert(yawDeg > 35.0f);
        assert(a->GetDeformedBeamCount() == 0 && a->GetBrokenBeamCount() == 0);

        // Barrier crash in LITE mode: ZERO rubber-ball rebound, emits sparks, records front minimal damage!
        assert(world.LoadVehicleFromFile(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck", Vector3(-24.0f, 0.0f, 0.0f)));
        a = world.GetActor();
        world.StepExactSubsteps(1000);
        const Vector3 fwd = a->GetDirection();
        a->SetParkingBrake(false);
        a->SetThrottle(1.0f);
        for (int i = 0; i < a->ar_num_nodes; ++i) a->ar_nodes[i].Velocity = fwd * 28.0f;
        world.SetPhysicsDetail(0);
        world.SetPhysicsDetail(1);
        world.StepExactSubsteps(1600);
        const float postRebound = (a->ar_nodes[0].Velocity.dotProduct(fwd));
        float lz[9] = {};
        float lEng = 0.0f;
        a->GetLiteDamageZones(lz, lEng);
        assert(a->GetDeformedBeamCount() == 0 && a->GetBrokenBeamCount() == 0);
        assert(postRebound > -4.5f);
        assert(lz[0] > 0.25f);
        std::cout << "  Kurogane S86 LITE 120Hz mode: speed=" << rigidSpd << " km/h, yaw=" << yawDeg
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
        Quaternion qRot(Degree(25.0f), Vector3::UNIT_Y);
        for (int i = 0; i < a->ar_num_nodes; ++i)
            a->ar_nodes[i].AbsPosition = qRot * a->ar_nodes[i].AbsPosition + Vector3(12.0f, 3.0f, -7.0f);
        assert(!fb.ComputeAdaptive(*a, 0.0025f));
        assert(fb.GetMeshRevision() == rev0);
        for (size_t k = 1; k < fbDef.forsetNodes.size(); ++k)
            a->ar_nodes[fbDef.forsetNodes[k]].AbsPosition += Vector3(0.05f * static_cast<float>(k), 0.0f, 0.0f);
        assert(fb.ComputeAdaptive(*a, 0.0025f));
        assert(fb.GetMeshRevision() == rev0 + 1);
        std::cout << "  Adaptive FlexBody: rigid motion skipped reskin, 5cm deform triggered rev " << rev0 << " -> " << fb.GetMeshRevision() << "\n";

        world.SetPhysicsDetail(0);
    }

    // Verify RoRnet Soft-Body Multiplayer Sync, Proxy Fallback, Hot-Swap & Inter-Actor Safety
    {
        const std::string gtText = readFileStr(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck");
        // Mismatched-topology proxy vehicle (adds 1 extra ballast node so node count != gtText -> triggers Proxy 6-DOF fallback!)
        std::string synthProxyText = gtText;
        const size_t bmPos = synthProxyText.find("\nbeams\n");
        if (bmPos != std::string::npos)
            synthProxyText.insert(bmPos, "\n137, 0.0, 0.5, 0.0, l 2.0\n");
        assert(world.LoadVehicleFromText(gtText, "kurogane_s86_gt.truck", Vector3(40.0f, 0.0f, 20.0f)));
        int remoteIdx = world.SpawnAdditionalVehicleAt(gtText, "kurogane_s86_gt.truck", Vector3(60.0f, 0.0f, 20.0f), 0.0f);
        assert(remoteIdx == 1);
        assert(world.SetActorNetworked(remoteIdx, true));
        assert(world.GetActorAt(remoteIdx)->IsNetworked());

        Actor* localA = world.GetActorAt(0);
        Actor* remoteA = world.GetActorAt(1);
        localA->ar_headlights_on = true;
        localA->ar_blinker_mode = 1;
        localA->SetParkingBrake(false);
        localA->SetThrottle(1.0f);
        world.StepExactSubsteps(2000);
        localA->ar_nodes[0].nd_damaged = true;

        std::vector<uint8_t> pkt1 = world.PackActorNetworkState(0, 1000);
        assert(pkt1.size() > 100);
        world.StepExactSubsteps(132);
        std::vector<uint8_t> pkt2 = world.PackActorNetworkState(0, 1066);
        assert(pkt2.size() == pkt1.size());

        assert(world.PushActorNetworkState(1, pkt1.data(), pkt1.size(), 1000.0));
        assert(world.PushActorNetworkState(1, pkt2.data(), pkt2.size(), 1066.0));
        assert(!remoteA->IsNetworkProxyMode());

        world.UpdateNetworkActors(1156.0);
        const float posErr = (remoteA->GetPosition() - localA->GetPosition()).length();
        assert(posErr < 0.05f);
        assert(remoteA->ar_headlights_on);
        assert(remoteA->ar_blinker_mode == 1);
        assert(remoteA->ar_nodes[0].nd_damaged);

        // Hot-swap remote actor 1 to a different vehicle (8-node ProxyCube) -> must enter Proxy 6-DOF fallback!
        assert(world.ReplaceVehicleAtFromText(1, synthProxyText, "proxy_cube.truck"));
        remoteA = world.GetActorAt(1);
        assert(remoteA != nullptr && remoteA->IsNetworked());
        assert(world.PushActorNetworkState(1, pkt1.data(), pkt1.size(), 2000.0));
        assert(world.PushActorNetworkState(1, pkt2.data(), pkt2.size(), 2066.0));
        assert(remoteA->IsNetworkProxyMode());
        world.UpdateNetworkActors(2156.0);
        const float proxyPosErr = (remoteA->GetPosition() - localA->GetPosition()).length();
        assert(proxyPosErr < 0.35f);

        world.SwitchNextActor();
        assert(world.GetActiveActorIndex() == 0);

        assert(world.LoadVehicleFromText(gtText, "kurogane_s86_gt.truck", Vector3(40.0f, 0.0f, 20.0f)));
        world.StepExactSubsteps(600);
        const Vector3 parkedPos0 = world.GetActorAt(0)->GetPosition();
        const int rCrashIdx = world.SpawnRemoteVehicleAt(gtText, "kurogane_s86_gt.truck", parkedPos0 + Vector3(4.6f, 0.0f, 0.0f), 0.0f);
        assert(rCrashIdx == 1);
        Actor* parkedLocal = world.GetActorAt(0);
        Actor* rammingRemote = world.GetActorAt(1);
        for (int i = 0; i < rammingRemote->ar_num_nodes; ++i)
            rammingRemote->ar_nodes[i].Velocity = Vector3(-22.0f, 0.0f, 0.0f);
        rammingRemote->UpdateBoundingBoxes();
        world.StepExactSubsteps(420);
        const int localDefAfterRam = parkedLocal->GetDeformedBeamCount();
        const float localDispAfterRam = (parkedLocal->GetPosition() - parkedPos0).length();
        assert(localDefAfterRam > 0 && localDispAfterRam > 0.15f);

        assert(world.RemoveVehicleAt(1));
        assert(world.GetActorCount() == 1);
        std::cout << "  RoRnet Multiplayer Sync: pkt=" << pkt1.size() << "B, fullPosErr=" << (posErr * 1000.0f)
                  << "mm, proxyPosErr=" << (proxyPosErr * 1000.0f) << "mm, remoteRamDef=" << localDefAfterRam
                  << ", disp=" << localDispAfterRam << "m, hotSwap+Remove OK\n";
    }

    // Verify Build 11 Physics Features: Node Grabber, Tow Rope, Ties/Lockgroups, Exhausts/SoundSources/Animators/Triggers,
    // TyrePressure, CruiseControl, Live In-Place Repair, and Command-Progress Network Packing!
    {
        const std::string gtText = readFileStr(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck");
        const std::string rallyText = readFileStr(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_rally.truck");
        assert(world.LoadVehicleFromText(gtText, "kurogane_s86_gt.truck", Vector3(20.0f, 0.0f, 20.0f)));
        world.StepExactSubsteps(400);
        Actor* car = world.GetActorAt(0);
        assert(car != nullptr);

        // 1. Node Grabber lift test
        const NodeNum_t grabNode = car->FindFrontOrRearTowNode(false);
        assert(grabNode != NODENUM_INVALID);
        const Vector3 p0 = car->ar_nodes[grabNode].AbsPosition;
        assert(world.SetNodeGrab(0, grabNode, p0 + Vector3(0.0f, 1.5f, 0.0f), 1.5f));
        world.StepExactSubsteps(600);
        const float liftDy = car->ar_nodes[grabNode].AbsPosition.y - p0.y;
        assert(liftDy > 0.25f && liftDy < 3.0f);
        world.ClearNodeGrab();
        world.StepExactSubsteps(1200);

        // 2. Tyre Pressure adjustment (15..95 PSI)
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
        car->SetCruiseControl(true, 12.0f);
        assert(car->IsCruiseControlActive());
        world.StepExactSubsteps(3000);
        assert(car->GetSpeedMs() > 3.5f);
        car->SetBrake(0.5f);
        world.StepExactSubsteps(80);
        assert(!car->IsCruiseControlActive());
        car->SetBrake(0.0f);

        // 4. Quick Tow Rope between two vehicles (Kurogane S86 Rally AWD towing Kurogane S86 GT)
        assert(world.LoadVehicleFromText(rallyText, "kurogane_s86_rally.truck", Vector3(20.0f, 0.0f, 20.0f)));
        world.StepExactSubsteps(300);
        const Vector3 leadPos0 = world.GetActorAt(0)->GetPosition();
        const int towedIdx = world.SpawnAdditionalVehicleAt(gtText, "kurogane_s86_gt.truck", leadPos0 - world.GetActorAt(0)->GetDirection() * 6.5f, 0.0f);
        assert(towedIdx == 1);
        world.SetActiveActor(0);
        world.GetActorAt(1)->SetParkingBrake(false);
        world.GetActorAt(0)->SetParkingBrake(false);
        world.StepExactSubsteps(200);
        const Vector3 towedPos0 = world.GetActorAt(1)->GetPosition();
        const int towId = world.ToggleQuickTowRope(0);
        assert(towId > 0 && !world.GetTethers().empty());
        world.GetActorAt(0)->SetThrottle(1.0f);
        world.StepExactSubsteps(4000);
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
        assert((dmgCar->GetPosition() - preRepairPos).length() < 1.0f);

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
        assert(ft->ar_exhausts.size() == 2);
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

    // 7. Kurogane S86 2000 Hz Stability (all configs)
    {
        struct FleetEntry {
            const char* relPath;
            const char* label;
            bool drivable;
            int maxAllowedDeformed;
        };
        const FleetEntry fleet[] = {
            {"/vehicles/kurogane_s86/kurogane_s86_gt.truck", "Kurogane S86 GT", true, 4},
            {"/vehicles/kurogane_s86/kurogane_s86_drift.truck", "Kurogane S86 Drift", true, 4},
            {"/vehicles/kurogane_s86/kurogane_s86_rally.truck", "Kurogane S86 Rally AWD", true, 4},
        };

        std::cout << "  [Kurogane S86 2000 Hz Stability]\n";
        world.SetPhysicsDetail(0);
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
            world.StepExactSubsteps(2400);
            const int defSettle = a->GetDeformedBeamCount();

            int defSteerL = defSettle, defSteerR = defSettle;
            if (entry.drivable)
            {
                a->SetSteering(1.0f);
                world.StepExactSubsteps(1200);
                defSteerL = a->GetDeformedBeamCount();
                a->SetSteering(-1.0f);
                world.StepExactSubsteps(1200);
                defSteerR = a->GetDeformedBeamCount();
                a->SetSteering(0.0f);
                if (a->HasEngine())
                {
                    a->SetThrottle(0.35f);
                    world.StepExactSubsteps(1600);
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
        const std::string gtText = readFileStr(assetsDir + "/vehicles/kurogane_s86/kurogane_s86_gt.truck");
        assert(world.LoadVehicleFromText(gtText, "kurogane_s86_gt.truck", Vector3(55.0f, 0.0f, 30.0f)));
        Actor* a = world.GetActorAt(0);
        assert(a != nullptr);
        a->SetParkingBrake(false);
        a->SetThrottle(0.0f);
        a->SetBrake(0.0f);
        a->SetSteering(0.0f);
        world.StepExactSubsteps(400);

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
        world.StepExactSubsteps(4000);
        const Vector3 d0 = a->GetDirection();
        const float yaw0 = std::atan2(d0.z, d0.x);
        world.StepExactSubsteps(16000);
        const Vector3 d1 = a->GetDirection();
        const float yaw1 = std::atan2(d1.z, d1.x);
        float dyaw = std::fabs(yaw1 - yaw0);
        if (dyaw > Math::PI) dyaw = 2.0f * Math::PI - dyaw;
        std::cout << "  Upside-down Kurogane S86 roof stability (8s): upY=" << a->GetUp().y
                  << ", dyaw=" << (dyaw * 57.2958f) << "deg, speed=" << a->GetSpeedKmh() << " km/h\n";
        assert(a->GetUp().y < -0.8f);
        assert(dyaw < 0.12f);
        assert(a->GetSpeedKmh() < 0.35f);
    }

    // 9. Fleet P1 regression: engine-coupled commands/rotators prime the engine (upstream ActorForcesEuler.cpp
    //    setHydroPump/setPrime) so they move at idle; with the engine off, needs_engine commands stay put.
    //    Upstream defaults: commands needs_engine=true, affect_engine=1; rotators needs_engine=false, coupling=1.
    verifyEnginePrimedCommands(world);

    // 10. Fleet P2/P3/P6/P7 regressions (hooks, spawn height, ties) on small inline rigs.
    verifyHookSemantics(world);
    verifySpawnIgnoresNoContactNodes(world);
    // Keep the 2 m reach test away from the proving ground ramps and ledges.
    assert(world.LoadCustomTerrain(4096, 1, 4096, Vector3(2048, 0, 2048), -9.81f, 2, 2, std::vector<float>(4, 0)));
    verifyTieSemantics(world);

    verifyReplay(assetsDir, gmCfg, tqCfg, inCfg);
    verifyHandlingAndParking(assetsDir, gmCfg, tqCfg, inCfg);
    verifyDrift(assetsDir, gmCfg, tqCfg, inCfg);

    std::cout << "ALL LEVEL B INTEGRATION TESTS PASSED.\n";
    return 0;
}

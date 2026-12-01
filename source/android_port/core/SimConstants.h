/*
    This source file is part of Rigs of Rods
    For more information, see http://www.rigsofrods.org/

    Rigs of Rods is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License version 3, as
    published by the Free Software Foundation.
*/

#pragma once

#include "BitFlags.h"
#include "OgreMathCompat.h"
#include <cstdint>
#include <cstring>

#define PHYSICS_DT 0.0005f // fixed dt of 0.5 ms (2000 Hz)

namespace RoR {

typedef int16_t NodeNum_t;
static const NodeNum_t NODENUM_INVALID = -1;
typedef int16_t WheelID_t;
typedef int16_t ActorInstanceID_t;
static const ActorInstanceID_t ACTORINSTANCEID_INVALID = -1;
typedef int16_t CineCameraID_t;
static const CineCameraID_t CINECAMERAID_INVALID = -1;
typedef int CommandkeyID_t;
static const CommandkeyID_t COMMANDKEYID_INVALID = -1;
typedef int EvHandlerFuncID_t;
static const EvHandlerFuncID_t EVHANDLERFUNCID_INVALID = -1;

/* maximum limits */
static const int   MAX_ACTORS                 = 5000;
static const int   MAX_WHEELS                 = 64;
static const int   MAX_SUBMESHES              = 500;
static const int   MAX_TEXCOORDS              = 3000;
static const int   MAX_CABS                   = 3000;
static const int   MAX_COMMANDS               = 84;
static const int   MAX_CAMERAS                = 10;
static const int   MAX_AEROENGINES            = 8;
static const int   MAX_SCREWPROPS             = 8;
static const int   MAX_SOUNDSCRIPTS_PER_TRUCK = 128;
static const int   MAX_CPARTICLES             = 10;
static const int   MAX_CAMERARAIL             = 50;
static const int   MAX_CLIGHTS                = 10;

static const float RAD_PER_SEC_TO_RPM         = 9.5492965855137f;

/* other global static definitions */
static const int   TRUCKFILEFORMATVERSION     = 3;

/* physics defaults */
static const float DEFAULT_RIGIDIFIER_SPRING    = 1000000.0f;
static const float DEFAULT_RIGIDIFIER_DAMP      = 50000.0f;
static const float DEFAULT_SPRING               = 9000000.0f;
static const float DEFAULT_DAMP                 = 12000.0f;
static const float DEFAULT_GRAVITY              = -9.807f;
static const float DEFAULT_DRAG                 = 0.05f;
static const float DEFAULT_BEAM_DIAMETER        = 0.05f;
static const float DEFAULT_COLLISION_RANGE      = 0.02f;
static const float DEFAULT_MINIMASS             = 50.0f;
static const float MIN_BEAM_LENGTH              = 0.1f;
static const float INVERTED_MIN_BEAM_LENGTH     = 1.0f / MIN_BEAM_LENGTH;
static const float BEAM_SKELETON_DIAMETER       = 0.01f;
static const float DEFAULT_WATERDRAG            = 10.0f;
static const float IRON_DENSITY                 = 7874.0f;
static const float BEAM_BREAK                   = 1000000.0f;
static const float BEAM_DEFORM                  = 400000.0f;
static const float BEAM_CREAK_DEFAULT           = 100000.0f;
static const float WHEEL_FRICTION_COEF          = 2.0f;
static const float CHASSIS_FRICTION_COEF        = 0.5f;
static const float SPEED_STOP                   = 0.2f;
static const float STAB_RATE                    = 0.025f;
static const float NODE_FRICTION_COEF_DEFAULT   = 1.0f;
static const float NODE_VOLUME_COEF_DEFAULT     = 1.0f;
static const float NODE_SURFACE_COEF_DEFAULT    = 1.0f;
static const float NODE_LOADWEIGHT_DEFAULT      = -1.0f;
static const float SUPPORT_BEAM_LIMIT_DEFAULT   = 4.0f;
static const int   DEFAULT_DETACHER_GROUP       = 0;
static const float DEFAULT_THERMAL_CONDUCTIVITY = 0.5f;
static const float DEFAULT_THERMAL_SPECIFIC_HEAT= 0.5f;
static const float BEAM_PLASTIC_COEF_DEFAULT    = 0.0f;
static const float DEFAULT_COMMAND_POWER        = 1.0f;
static const float ROTATOR_FORCE_DEFAULT        = 10000000.0f;
static const float ROTATOR_TOLERANCE_DEFAULT    = 0.0f;
static const float BOUNDING_BOX_PADDING         = 0.1f;

enum BeamType : short
{
    BEAM_NORMAL       = 0,
    BEAM_HYDRO        = 1,
    BEAM_VIRTUAL      = 2,
    BEAM_INVISIBLE    = 3,
    BEAM_INVISIBLE_HYDRO = 4,
};

enum SpecialBeam : short
{
    NOSHOCK,
    SHOCK1,
    SHOCK2,
    SHOCK3,
    TRIGGER,
    SUPPORTBEAM,
    ROPE
};

enum HydroFlags : BitMask_t
{
    HYDRO_FLAG_SPEED        = BITMASK(1),
    HYDRO_FLAG_DIR          = BITMASK(2),
    HYDRO_FLAG_AILERON      = BITMASK(3),
    HYDRO_FLAG_RUDDER       = BITMASK(4),
    HYDRO_FLAG_ELEVATOR     = BITMASK(5),
    HYDRO_FLAG_REV_AILERON  = BITMASK(6),
    HYDRO_FLAG_REV_RUDDER   = BITMASK(7),
    HYDRO_FLAG_REV_ELEVATOR = BITMASK(8),
};

enum AnimFlags : BitMask_t
{
    ANIM_FLAG_AIRSPEED      = BITMASK(1),
    ANIM_FLAG_VVI           = BITMASK(2),
    ANIM_FLAG_ALTIMETER     = BITMASK(3),
    ANIM_FLAG_AOA           = BITMASK(4),
    ANIM_FLAG_FLAP          = BITMASK(5),
    ANIM_FLAG_AIRBRAKE      = BITMASK(6),
    ANIM_FLAG_ROLL          = BITMASK(7),
    ANIM_FLAG_PITCH         = BITMASK(8),
    ANIM_FLAG_THROTTLE      = BITMASK(9),
    ANIM_FLAG_RPM           = BITMASK(10),
    ANIM_FLAG_ACCEL         = BITMASK(11),
    ANIM_FLAG_BRAKE         = BITMASK(12),
    ANIM_FLAG_CLUTCH        = BITMASK(13),
    ANIM_FLAG_TACHO         = BITMASK(14),
    ANIM_FLAG_SPEEDO        = BITMASK(15),
    ANIM_FLAG_PBRAKE        = BITMASK(16),
    ANIM_FLAG_TURBO         = BITMASK(17),
    ANIM_FLAG_SHIFTER       = BITMASK(18),
    ANIM_FLAG_AETORQUE      = BITMASK(19),
    ANIM_FLAG_AEPITCH       = BITMASK(20),
    ANIM_FLAG_AESTATUS      = BITMASK(21),
    ANIM_FLAG_TORQUE        = BITMASK(22),
    ANIM_FLAG_HEADING       = BITMASK(23),
    ANIM_FLAG_DIFFLOCK      = BITMASK(24),
    ANIM_FLAG_STEERING      = BITMASK(25),
    ANIM_FLAG_EVENT         = BITMASK(26),
    ANIM_FLAG_AILERONS      = BITMASK(27),
    ANIM_FLAG_ARUDDER       = BITMASK(28),
    ANIM_FLAG_BRUDDER       = BITMASK(29),
    ANIM_FLAG_BTHROTTLE     = BITMASK(30),
    ANIM_FLAG_PERMANENT     = BITMASK(31),
    ANIM_FLAG_ELEVATORS     = BITMASK(32),
};

enum ShockFlags : BitMask_t
{
    SHOCK_FLAG_NORMAL           = BITMASK(1),
    SHOCK_FLAG_LACTIVE          = BITMASK(3),
    SHOCK_FLAG_RACTIVE          = BITMASK(4),
    SHOCK_FLAG_ISSHOCK2         = BITMASK(5),
    SHOCK_FLAG_ISSHOCK3         = BITMASK(6),
    SHOCK_FLAG_SOFTBUMP         = BITMASK(7),
    SHOCK_FLAG_ISTRIGGER        = BITMASK(8),
    SHOCK_FLAG_TRG_BLOCKER      = BITMASK(9),
    SHOCK_FLAG_TRG_CMD_SWITCH   = BITMASK(10),
    SHOCK_FLAG_TRG_CMD_BLOCKER  = BITMASK(11),
    SHOCK_FLAG_TRG_BLOCKER_A    = BITMASK(12),
    SHOCK_FLAG_TRG_HOOK_UNLOCK  = BITMASK(13),
    SHOCK_FLAG_TRG_HOOK_LOCK    = BITMASK(14),
    SHOCK_FLAG_TRG_CONTINUOUS   = BITMASK(15),
    SHOCK_FLAG_TRG_ENGINE       = BITMASK(16)
};

enum class WheelBraking
{
    NONE = 0,
    FOOT_HAND = 1,
    FOOT_HAND_SKID_LEFT = 2,
    FOOT_HAND_SKID_RIGHT = 3,
    FOOT_ONLY = 4
};

enum class WheelPropulsion
{
    NONE = 0,
    FORWARD = 1,
    BACKWARD = 2
};

enum class WheelSide
{
    INVALID = 0,
    LEFT = 1,
    RIGHT = 2
};

enum class SimGearboxMode : int
{
    AUTO = 0,
    SEMI_AUTO = 1,
    MANUAL = 2,
    MANUAL_STICK = 3,
    MANUAL_RANGES = 4
};

enum ActorType
{
    NOT_DRIVEABLE = 0,
    TRUCK = 1,
    AIRPLANE = 2,
    BOAT = 3,
    MACHINE = 4
};

enum class ActorState
{
    LOCAL_SIMULATED,
    NETWORKED_OK,
    NETWORKED_HIDDEN,
    LOCAL_REPLAY,
    LOCAL_SLEEPING,
    DISPOSED
};

enum CollisionEventFilter
{
    EVENT_ALL = 0,
    EVENT_AVATAR = 1,
    EVENT_TRUCK = 2,
    EVENT_TRUCK_WHEELS = 3,
    EVENT_AIRPLANE = 4,
    EVENT_BOAT = 5,
    EVENT_DELETE = 6
};

} // namespace RoR

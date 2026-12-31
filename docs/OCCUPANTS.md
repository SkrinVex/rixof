# People in vehicles: the `occupants` section and character skins

*[Русская версия](OCCUPANTS.ru.md)* · *[Other extensions of the `.truck` format](TRUCK_EXTENSIONS.md)*

The `occupants` section of a vehicle file tells Rixof where people sit, how big they are, which steering wheel the
driver holds and which levers belong to which commands. If the section is present, everything is taken from it and
nothing is guessed. Vehicles without it keep working: the game looks for seats itself, puts the driver's hands on the
steering wheel if the vehicle has a real one, and on the knees if it does not.

Available in Rixof 1.5.4 and later.

- [Where the section goes](#where-the-section-goes)
- [Coordinates](#coordinates)
- [Quick start](#quick-start)
- [Reference](#reference)
- [Order of decisions](#order-of-decisions)
- [Frontal airbags](#airbags)
- [Errors](#errors)
- [Seats and tuning parts](#seats-and-tuning-parts)
- [Examples](#examples)
- [Character skins](#character-skins)
- [Gear](#gear)

## Where the section goes

Put it at the very end of the `.truck` file, **after the `end` line**. Rigs of Rods stops at `end` and ignores
everything below, so the file keeps working there. In the middle of the file the original game would read these lines
as data of the previous section.

```
...
end

occupants
version 1
seat driver driver 0.035, 0.405, -0.366, 19, 0, 0.92
wheel auto
end
```

- Values are separated by spaces or commas; `;` starts a comment.
- The section ends with its own `end`.
- One section per file. A second one is reported and skipped.

## Coordinates

The same as in `nodes` and `cinecam` of the file: metres, x to the rear, y up, z to the left for a vehicle that faces
−x. Numbers can be copied from Blender or from neighbouring nodes. Vehicles that face another way are supported: the
direction is taken from the `cameras` section.

## Quick start

1. Take the position of `cinecam`: it is where the driver's eyes are.
2. For a vehicle facing −x the hip point is about `x − 0.12`, `y − 0.61`, the same `z` (size 0.92, backrest 16°).
3. Write one `seat` line for the driver and `wheel auto`.
4. Load the vehicle, look at it from the side and from first person, then move the hip point by a few centimetres
   until the back touches the seat and the legs lie on the cushion.
5. Add the passengers. Seats side by side normally differ only in the sign of `z`.

## Reference

### Lines for the whole vehicle

| Line | Meaning |
|---|---|
| `version 1` | version of the format |
| `driver auto` | the driver appears automatically; the default |
| `driver off` | no driver ever: a model with its own driver, a vehicle without a cabin |
| `attach n0 nx ny` | nodes of the origin, the x axis and the y axis of the part that carries the seats: a slewing cabin, a tilting cab. Without this line the seats belong to the frame |

### `seat`

```
seat <name> <driver|passenger> x, y, z, backrest, yaw, size
```

| Value | Meaning |
|---|---|
| name | unique within the file. `driver`, `front`, `rear_left`, `rear_middle`, `rear_right` are translated in the menu, other names are shown as written |
| role | at most one `driver`; the number of passengers is not limited in the file, but there can be at most 48 people in the world at a time |
| `x, y, z` | the hip point, between the hip joints. The top of the cushion is about 0.09 m below it |
| backrest | degrees back: 14–20 in a car, 5–12 in a truck or a van. Negative leans forward, for motorcycles. −90…90 |
| yaw | 0 faces forward, 90 to the left, 180 backward |
| size | 1.0 is a person of about 1.73 m. 0.92 fits most cars. 0.4…1.5 |

All lines below belong to the last `seat`.

### `wheel`

```
wheel auto [radius]
wheel x, y, z, tilt, radius, turn
```

`auto` takes the centre, the tilt, the size of the rim and the shown angle from the steering wheel model of the
vehicle: a `props` entry with a steering wheel, or a prop with `add_animation … source: steeringwheel`. The radius is
only needed if it is measured wrongly.

The second form describes a wheel by hand, for one that is part of another mesh. `tilt`: 0 is a vertical rim facing the
driver, 90 lies flat; about 25 in a car, 60 in a bus. `turn`: degrees from lock to lock. Radius 0.05…0.6.

### `grip`, `regrip`, `regrip_time`

```
grip L 9.25
grip R 2.75
regrip L cw  10.65 8.15
regrip L ccw 7.95  10.10
regrip R cw  4.05  1.90
regrip R ccw 1.35  3.85
regrip_time 0.19 0.045
```

These are the default values; write only what should differ. Places on the rim are hours of a clock as the driver sees
it: 12 is the top, 3 the right, 9 the left. The left hand lives in 6…12, the right one in 0…6, where 0 is 12 o'clock.

- `grip`: where a hand rests on a straight road.
- `regrip`: with the wheel turning right (`cw`) or left (`ccw`) a hand rides with the rim to the first place, lets go
  and takes the rim again at the second one. The hands never let go together.
- `regrip_time`: seconds in the air and metres away from the rim.

At high steering speeds the rim can slip through a palm. During a transfer the fingers open and the hand
travels outside the rim. After 0.28 s at a steady angle, even at full lock, hands far from their `grip`
positions return to them one at a time.

### `lever`, `lever_return`

```
lever <name> <L|R> kx, ky, kz, px, py, pz, ax, ay, az, degrees, command+, command-
lever_return 1.2
```

`k` is the knob the hand holds, `p` the pivot, `a` the axis the lever swings about. Axis `0,0,1` moves it forward and back, `1,0,0` sideways. The
commands are the numbers of the `commands`/`commands2` section: with the first one the lever goes to +degrees, with the
second to −degrees. A second line with the same name adds another axis, as on an excavator joystick.

If the vehicle has a lever prop animated by the same commands (`add_animation … source: event, event: COMMANDS_01`),
the hand follows that prop, and the angle of this line is only used when there is none.

`gear gear` instead of the command numbers makes it a gear lever: the hand goes there for each shift. `gear auto` is the
selector of an automatic gearbox: the hand goes there only for P, R, N, D and when the player shifts himself.

```
lever gear R -0.350, 0.860, 0.030, -0.350, 0.640, 0.030, 0,0,1, 20, gear, gear
```

Usually this line is not needed. If the vehicle has a prop animated by `shifterman1`, `shifterman2`, `shifterlin`,
`sequential` or `autoshifterlin` within reach of the driver, the game takes it for the gear lever, and the hand holds its
upper end. A lever that is part of the cabin mesh cannot move: make it a prop of its own, with the origin at the pivot.

- With a wheel, the hand is on the wheel and goes to the lever while its command is worked. `lever_return` is the time
  in seconds after which it comes back.
- Without a wheel the hands always lie on the levers: on the last one used, at first on the first one in the file.

### `pedals`

```
pedals gx, gy, gz, bx, by, bz[, cx, cy, cz]
```

Where the ball of the foot presses the gas, the brake and the clutch pedal. The right foot goes from gas to brake, the
left one works the clutch if its point is given. Without this line a driver with a steering wheel works pedals in front
of the feet; write it when the pedals are visible or animated.

### `hold`

```
hold <L|R> x, y, z, fx, fy, fz, n0, nx, ny
```

A fixed grip on a part that moves by itself, for example a motorcycle handlebar. `x, y, z` is the point of the grip,
`fx, fy, fz` the direction of the fingers, and the three nodes are the ones that carry the part: usually those of its
prop.

### `hands`, `legs`

| Line | Meaning |
|---|---|
| `hands knees` | hands on the knees even if there is a wheel. Passengers have it anyway |
| `hands auto` | the default |
| `legs xL, yL, zL, xR, yR, zR` | where the feet stand: the floor or the pedals. Without it, in front of the seat |

## Order of decisions

1. The position sliders of the DUMMIES panel are added to everything else.
2. With an `occupants` section the seats, the wheel and the levers come only from it.
3. Without it the game guesses the seats from the driver camera and the cabin. The wheel is held only if there is a
   steering wheel model near the driver.
4. A trailer, a load or a vehicle without a driver camera gets no driver by default. One can be seated by hand.

What the hands do, by priority: limp after a crash, the gear lever, a lever behind the steering wheel (wipers, washer,
indicators; see [`;rixof_stalks`](TRUCK_EXTENSIONS.md#wiper-and-indicator-levers)), a worked lever, `hold`, the steering wheel,
the knees.

## Collisions

People in a cabin wear a belt. A hit throws them into it: the body and the head swing on, the hands are torn off the wheel,
the feet off the pedals, and in a car that tumbles they are thrown about until it lies still. Then they sit up and reach for
the wheel again. Bumps and hard braking only make them sway. After a hard hit, from some 45 km/h into a wall, the head hangs
for a moment; only a very heavy one, from some 75 km/h, knocks them out, and then they hang in the belt with loose arms. A car
on its side or its roof does not knock anybody out. On a motorcycle there is no belt, and much less is enough. The view from
the cabin goes along with the head. Nothing has to be written for this.

The player can take the belts off: everybody's in the round menu (DRIVE) and at the top of the dummies panel, one person's
with the belt button beside the seat in that panel. Without it hard braking still leaves people in the seat, a wall at some
45 km/h throws them into the wheel and leaves them senseless in the cabin, and a fast one, from some 80 km/h, throws them out
of the car. This works in every vehicle with a cabin.

## `airbags`

Frontal airbags are optional. Put a separate `airbags` block after the `end` of `occupants`.
This F82 example refers to the seats named `driver` and `front` in `occupants`.

```
airbags
version 1
threshold 6.0
bag driver -0.177, 0.873, 0.371, 20.2, 0.46, 0.46, 0.305
bag front -0.414, 0.908, -0.371, 10, 0.57, 0.46, 0.505
end
```

Each `bag` line gives a seat name, mount x, y, z in `nodes` coordinates, tilt above horizontal in degrees
(−60…60), then deployed width, height and depth in metres (0.1…1 each). Depth runs from the mount towards
the occupant. Use the wheel hub for the driver and the opening in the dashboard for the passenger. Up to two
forward-facing seats (zero yaw) can have one module each. Keep the mount within 1.5 m of the hip point.

`threshold` sets the required rapid loss of longitudinal velocity in m/s (3…30, default 6). The sensor checks
impact direction and accumulates changes in velocity with a 0.105 s decay time. Only occupied seats deploy
in a frontal impact. Pressure builds over 0.045 s, cushions the head and chest, then falls as the bag vents.
The fabric remains visible. Resetting the vehicle or fully repairing it restores the modules.

## Open doors

In a crash people stay inside the cabin. If a door of the vehicle is open while it rolls over, or the person is senseless,
they can fall out on that side. The game takes for doors the parts opened by the player whose name contains "door", so nothing has to be
written for this.

## Errors

A wrong line is skipped, the vehicle still loads, and the compatibility report shows the line number and the reason.
Lines that belong to a skipped `seat` are skipped with it. An unknown word is only reported, so files of later versions
load in older builds.

## Seats and tuning parts

The game reads the steering wheel that is shown at the moment: if a part of a [configurator
slot](TRUCK_EXTENSIONS.md#exchangeable-parts) replaces it, the hands go to the new rim. A part that brings another seat
can move a person with the item `seat:<name>=<right> <up> <forward> [backrest]`, in metres and degrees:

```
;rixof_part seats, bucket, Bucket seats, Ковши, bucket_seats.mesh, seat:driver=0 -0.03 -0.02 22, seat:front=0 -0.03 -0.02 22
```

## Examples

A car, right-hand drive, four seats:

```
occupants
version 1
seat driver driver 0.035, 0.405, -0.366, 19, 0, 0.92
wheel auto
legs -0.480, 0.210, -0.276, -0.480, 0.210, -0.456
seat front passenger 0.040, 0.405, 0.366, 20, 0, 0.92
seat rear_left passenger 0.860, 0.470, 0.330, 24, 0, 0.84
seat rear_right passenger 0.860, 0.470, -0.330, 24, 0, 0.84
end
```

A bus with a wheel described by hand and a seat that faces backward:

```
occupants
version 1
seat driver driver -3.900, 1.350, 0.750, 5, 0, 0.95
wheel -4.350, 1.650, 0.750, 60, 0.230, 900
seat r1a passenger -2.200, 1.400, 0.900, 10, 0, 0.92
seat back1 passenger 3.600, 1.500, 0.000, 10, 180, 0.92
end
```

An excavator with two joysticks in a slewing cabin:

```
occupants
version 1
attach 12 13 14
seat driver driver 0.100, 1.450, 0.000, 8, 0, 0.92
lever left L -0.250, 1.720, 0.300, -0.250, 1.500, 0.300, 0,0,1, 18, 1, 2
lever left L -0.250, 1.720, 0.300, -0.250, 1.500, 0.300, 1,0,0, 18, 3, 4
lever right R -0.250, 1.720, -0.300, -0.250, 1.500, -0.300, 0,0,1, 18, 5, 6
lever right R -0.250, 1.720, -0.300, -0.250, 1.500, -0.300, 1,0,0, 18, 7, 8
legs -0.450, 1.080, 0.120, -0.450, 1.080, -0.120
end
```

A motorcycle:

```
occupants
version 1
seat driver driver 0.035, 0.840, 0.000, -18, 0, 0.92
hold L -0.435, 1.070, 0.340, -0.9, -0.35, -0.25, 10, 12, 13
hold R -0.435, 1.070, -0.340, -0.9, -0.35, 0.25, 10, 12, 13
legs 0.010, 0.330, 0.200, 0.010, 0.330, -0.200
end
```

A vehicle with a seat but nothing to hold:

```
occupants
version 1
seat driver driver 0.000, 0.480, 0.000, 0, 0, 0.92
hands knees
end
```

## Character skins

Players can add their own characters. Create a folder `characters` in the data folder of the game and put the models, the
pictures and a file `skins.json` there:

- Windows: `%APPDATA%\Godot\app_userdata\Rixof\characters`
- Linux: `~/.local/share/godot/app_userdata/Rixof/characters`

The built-in characters in
[`godot_project/assets/characters/`](https://github.com/SkrinVex/rixof/tree/main/godot_project/assets/characters) are
made the same way and can serve as an example.

```json
{
 "version": 1,
 "skins": [
  {
   "id": "my_driver",
   "name": {"en": "My driver", "ru": "Мой водитель"},
   "file": "my_driver.glb",
   "preview": "my_driver.png",
   "scale": 0.92,
   "roles": ["driver", "passenger"]
  }
 ]
}
```

| Field | Meaning |
|---|---|
| `id` | unique; ids of the built-in skins cannot be replaced |
| `file`, `preview` | relative to `skins.json`, inside its folder. The preview is a square picture |
| `scale` | size used in vehicles without an `occupants` section |
| `roles` | where the skin is offered |

Requirements for the model:

- glTF binary (`.glb`), T-pose, facing +Z, metres.
- The skeleton of
  [`crash_dummy.glb`](https://github.com/SkrinVex/rixof/blob/main/godot_project/assets/models/crash_dummy.glb): the same bone names (`DEF-hips`, `DEF-spine.001` …) and the same orientation of
  the bones. Proportions may differ. Optional bones `EYE.L` and `EYE.R` set the position of the eyes.
- A mesh `Body` and a separate mesh `Head`: in first person the head is hidden and only casts a shadow. Everything on
  the head (hair, cap) belongs to `Head`.
- An optional blend shape `Blink` on `Head` makes the character blink.
- About 30 000 triangles or fewer, 5–6 materials.

The skins of the driver and the passengers are stored for each vehicle. If a skin is removed, the crash dummy takes its
place.

Who is at the wheel and on foot is chosen in the main menu: **Character**. The driver and the passengers of one vehicle are
changed in the game: round menu, **Dummies**.

## Gear

Available in Rixof 1.8 and newer. Everybody can be given a helmet, pads and other things: the player's character in the main menu, the people in the vehicle in
the round menu (**Safety gear**). One thing goes on each place. Everything is fitted to any skin, also to your own.

A thing takes away a part of the injury from a blow on the part of the body it covers. A light blow is softened as in the
table, a very heavy one less, down to 0.6 of the number. The jerk of the belt and a hard stop are not softened by a helmet,
only by the neck brace and a little by the body armour. Gear does not change how the body moves in a crash.

| Thing | Takes from a blow |
|---|---|
| Full-face helmet | head 80%, neck 30% |
| Open helmet | head 62%, neck 10% |
| Bicycle helmet | head 48% |
| Tanker helmet | head 38% |
| Hard hat | head 35% |
| Bucket, ushanka, traffic cone | head 20, 12, 6% |
| Neck brace | neck 50%, from a jerk 55% |
| Body armour | chest 60% (from a jerk 15%), pelvis 25%, elbows 35% |
| Elbow pads | elbows 75% |
| Gloves | hands 60% |
| Knee pads | knees 75%, feet 40% |
| Santa hat, sunglasses, hi-vis vest | just for looks |

The injury report shows what was worn and what the same blows would have done without it. Gear is remembered for each vehicle,
saved with the world and seen by other players.

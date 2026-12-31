# Rixof extensions of the `.truck` format

*[Русская версия](TRUCK_EXTENSIONS.ru.md)*

Rixof reads the usual Rigs of Rods vehicle files and adds a few things of its own. All of them are optional: a vehicle
without them works as before, and a vehicle with them still loads in Rigs of Rods, which does not see them.

The extensions are available in Rixof 1.5.4 and later, those of the windscreen in Rixof 1.6 and later, and `;rixof_brakes` in Rixof 1.7 and later.

| Extension | What it does |
|---|---|
| [`;rixof_cabin_light`](#cabin-light) | a lamp on the cabin ceiling |
| [`;rixof_ignition_glow`](#ignition-glow) | materials that shine while the ignition is on: daytime running lights, screens |
| [`;rixof_parking_sensors`](#parking-sensors) | parking sensors with a display and a sound |
| [`;rixof_plate`](#number-plates) | where the number plates belong |
| [`;rixof_windscreen`, `;rixof_wiper`, `;rixof_washer`](#windscreen-wipers-and-washer) | rain, dirt and snow on the windscreen, wipers that clean exactly what they reach, the washer |
| [`;rixof_stalks`](#wiper-and-indicator-levers) | levers behind the steering wheel for a cabin that has none |
| [`;rixof_cut`](#cutting-pieces-out-of-a-mesh) | leaves pieces of a mesh out, like wipers that are part of the body |
| [`;rixof_tc_slip`](#traction-control-limit) | the wheel slip at which traction control steps in |
| [`;rixof_mud_tyres`](#mud-tyres) | how well the tread bites in mud |
| [`;rixof_side_slide`](#sliding-broadside) | tyres that let go when the car flies sideways, so that it does not roll over |
| [`;rixof_start_4wd`](#low-range-and-part-time-4x4) | a car with switchable 4WD that appears with it on |
| [`;rixof_zone`](#body-zones) | which meshes are the doors, the hood, the boot lid and the bumpers |
| [`;rixof_smooth_body`](#smooth-damage) | the body bends smoothly in a crash, without creases and holes |
| [`;rixof_bike`](#motorcycle) | a motorcycle on two wheels that leans into turns |
| [`;rixof_open_cockpit`](#open-cockpit) | open-air cockpit acoustics and camera (no cabin muffling or side window) |
| [`;rixof_brakes`](#glowing-brake-discs) | glowing brake discs or drums and optional calipers on any wheel |
| [`;rixof_gauge_panel`](#instrument-panel) | an instrument panel with working lamps, a gear display and a trip counter |
| [`;rixof_slot`, `;rixof_part`, `;rixof_fitted`](#exchangeable-parts) | bumpers, wheels, spoilers and liveries the player can swap |
| [`occupants`](OCCUPANTS.md) | seats, driver, steering wheel, levers and pedals; described in a [separate document](OCCUPANTS.md) |
| [`airbags`](OCCUPANTS.md#airbags) | driver and front passenger airbags |

## How to write them

Lines that start with `;rixof_` are comments for Rigs of Rods.

- Put them anywhere before the `end` line, but not on the first line: that is the name of the vehicle. A good place is
  right below the name.
- Write the keyword in lower case, with no space after `;` and one space before the values.
- One entry is one line; it cannot be continued on the next one.
- Each `.truck` file needs its own lines. Several versions of a car in one archive do not share them.

Write `occupants` and `airbags` after the main `end`. Each section has its own closing `end`.

A short example:

```
My Car GT
;rixof_cabin_light #ffe0b0
;rixof_parking_sensors rear
;rixof_tc_slip 0.05
;rixof_zone hood: mycar_hood.mesh
```

## Suspension and collisions

Three things work on every vehicle, also on mods, and need no lines in the file.

**Suspension setup.** The player can change spring rate, bump and rebound damping, ride height and anti-roll bars for each
axle. Rixof finds the springs by itself: it works out how the vehicle stands under its own weight and looks at which
beams between wheel and body give way. `shocks`, `shocks2`, `shocks3` and leaves or coils made of soft beams all count.
A vehicle whose wheels are fixed to the frame, like a tractor or an excavator, has nothing to adjust, and the tab says so.
For good results:

- let the springs carry the weight, not the beams that guide the wheel;
- give the stops (`support` beams) enough strength: a car lowered all the way lies on them.

**Progression of `shocks2`.** One difference from Rigs of Rods: a compressed spring never pushes back harder than it was
pushed in. With a short rebound travel it did, and the car bobbed on the spot for ever.

**Posts and other cars.** A thin post is caught by the panels (`submesh` with `cab`) and by the beams of the vehicle, not
only by its nodes, so it cannot slip between two nodes at speed. For a map: any upright collision box up to 70 cm wide
counts as a post. In a crash between two cars, a node up to 12 cm behind a panel of the other car is pushed back out.

## Cabin light

```
;rixof_cabin_light [#rrggbb]
```

Adds a lamp to the ceiling of the cabin. The value is the colour of the light; without it the lamp is warm white
(`#ffe0b0`).

The place is found automatically: the ceiling in the middle of the car, slightly behind the driver's eyes. The vehicle
needs a driver camera (`cinecam`). No separate mesh is required.

The player switches the lamp in the radial menu, LIGHTS → CABIN:

| Mode | Behaviour |
|---|---|
| AUTO | the default: on while a door is open and for two seconds after it is shut |
| ON | always on |
| OFF | always off |

AUTO reacts to doors that Rixof recognises (see [body zones](#body-zones)) and to `commands` whose description contains
the word "door".

## Ignition glow

```
;rixof_ignition_glow <material> [brightness] [front|rear], <material> [brightness] [front|rear] ...
```

The listed materials shine as long as the ignition is on, whatever the light switch says. Use it for daytime running
lights, rings around the headlamps and screens in the cabin.

| Value | Meaning |
|---|---|
| `material` | the name of a material of the vehicle |
| `brightness` | 0 to 8, 1.8 if left out |
| `front`, `rear` | the material belongs to the lamps of that end and goes out when that end is smashed |

```
;rixof_ignition_glow mycar_drl 2.4 front, mycar_screen 0.9
```

The material shines with its own texture. It gives no light to the road; for that use `flares`.

## Parking sensors

```
;rixof_parking_sensors [front] [rear]
```

Write the ends that have sensors. Without values both ends have them.

| Line | Result |
|---|---|
| `;rixof_parking_sensors rear` | rear only |
| `;rixof_parking_sensors front rear` | front and rear |
| `;rixof_parking_sensors` | the same as `front rear` |

There are four sensors at each end. They are placed along the outline of the body, so no coordinates are needed. The
vehicle needs a driver camera (`cinecam`). Coupled trailers and loads are not taken for obstacles.

- The sensors see up to 1.5 m. The closer the obstacle, the faster the beeps; from 0.3 m the tone is continuous and the
  display shows STOP.
- They switch on with reverse gear and stay on until the car goes faster than 15 km/h.
- Front sensors also work when driving forward slowly, below 10 km/h, for obstacles nearer than 0.8 m.
- The ignition must be on.

The player switches them in the radial menu, DRIVE → PARKING. They are on by default.

## Number plates

The player can put number plates on any vehicle: a country, a number and a region, or a text of their own. Rixof looks for
the place itself, a flat spot in the middle of the bumper or the boot lid, so no line is needed. Write one when it finds the
wrong spot:

```
;rixof_plate front|rear <x> <y> <z>
;rixof_plate front|rear none
```

| Line | Result |
|---|---|
| `;rixof_plate rear 2.2 0.683 0.008` | the middle of the rear plate, in the coordinates of the `nodes` section |
| `;rixof_plate front none` | no plate in front |

- The point only says where to look: the plate is laid flat on the outermost metal there. It measures 520 × 112 mm, or about 290 × 170 mm when the player picks a square one.
- It hangs on the panel it covers. It goes along with a boot lid or a bumper, bends with them and falls off in a hard crash.
- Plates that are part of the model are replaced when their mesh is separate and has `licenseplate`, `licenceplate`,
  `numberplate` or `numplate` in its name (`_` and `-` do not matter). They also show Rixof the place. A plate painted into the
  body texture stays; put ours over it with the line above.
- The vehicle needs a `cameras` section: it tells front from rear.
- The player can move the plates up, down and sideways and tilt them.

## Windscreen, wipers and washer

*Available in Rixof 1.6 and later.*

```
;rixof_windscreen <mesh>
;rixof_wiper <x> <y> <z>, <arm>, <blade>, <parked>, <sweep> [, frame|flat [, <tilt>]]
;rixof_washer <x> <y> <z> [hidden]
```

Rain, mud, snow and the fluid of the washer lie on the windscreen, and a wiper takes away what it passes over. What it does
not reach stays. The player switches them with the buttons in the bar of the lights, in the radial menu under LIGHTS, or
with the keys I (off, with pauses, slow, fast) and Shift+I (washer). The ignition must be on.

A vehicle without these lines gets wet windows in the rain, but nothing cleans them.

**`;rixof_windscreen`** names the mesh of the glass, as in `flexbodies`. It may hold the other windows too: Rixof takes the
pane at the front that looks forward. The glass must have a transparent material (`flexmesh_transparent` or
`mesh_transparent`), and the vehicle needs a `cameras` section.

**`;rixof_wiper`** is one wiper, up to four per vehicle:

| Value | Meaning |
|---|---|
| `x y z` | the pivot, in the coordinates of the `nodes` section. It is laid onto the glass, so a few centimetres more or less do no harm |
| `arm` | metres from the pivot to the middle of the blade |
| `blade` | length of the blade in metres |
| `parked` | where the wiper rests, in degrees as the driver sees it: 0 points to the right, 90 up, 180 to the left |
| `sweep` | how far it turns from there: positive is counter-clockwise, negative clockwise |
| `frame`, `flat` | the look: a frame with claws, as on older cars, or a flat blade. `frame` if left out |
| `tilt` | degrees between the arm and the blade, 0 if left out. For wipers whose blade lies level while the arm stands at an angle |

**`;rixof_washer`** is one nozzle, up to six per vehicle. `hidden` draws none: the car has its own, or it is under the
edge of the bonnet.

```
;rixof_windscreen mycar_glass.mesh
;rixof_wiper -0.835 0.891 0.589, 0.47, 0.59, 5, 82, flat
;rixof_wiper -0.878 0.877 0.114, 0.535, 0.43, 13, 82, flat
;rixof_washer -0.925 0.955 0.300
;rixof_washer -0.925 0.955 -0.220
```

- The wipers lie on the real glass, also on a curved one and after it was bent in a crash.
- Two wipers must not meet: give both the same direction, or let them run towards each other with enough room between.
- A blade that leaves the glass is drawn over the frame. Shorten it, or change `parked` and `sweep`.
- Are there wipers in the model already? Take them out with [`;rixof_cut`](#cutting-pieces-out-of-a-mesh).

**Rear windscreen and rear wiper** *(Rixof 1.7 and later)* work the same way for hatchbacks, wagons and SUVs:

```
;rixof_rear_windscreen mycar_trunk_glass.mesh
;rixof_rear_wiper 1.725 0.935 -0.02, 0.34, 0.40, 14, 152, frame
```

Angles for a rear wiper are measured looking at the rear glass from behind the vehicle (`0` right, `90` up, `180` left). You can also use `;rixof_windscreen rear <mesh>` or add `rear` to `;rixof_wiper` and `;rixof_rear_washer`.

## Wiper and indicator levers

*Available in Rixof 1.6 and later.*

```
;rixof_stalks both|wipers [, flat|rod] [, <depth>]
```

Draws levers behind the steering wheel. The driver works them: his hand leaves the wheel, moves the lever and comes back.

| Value | Meaning |
|---|---|
| `both` | a lever for the wipers and one for the indicators |
| `wipers` | only the one for the wipers, when the model has a lever for the indicators |
| `flat`, `rod` | broad flat levers as in newer cars, or thin rods with a knob. `flat` if left out |
| `depth` | metres from the middle of the rim to the levers, 0.06 if left out |

The lever of the indicators is on the side of the driver's door, the one of the wipers opposite. The steering wheel is found
as described in [people in vehicles](OCCUPANTS.md). Without a steering wheel there are no levers.

## Cutting pieces out of a mesh

*Available in Rixof 1.6 and later.*

```
;rixof_cut <mesh> <x1> <y1> <z1> <x2> <y2> <z2>
```

Every separate piece of the mesh that lies wholly inside the box is left out. Two opposite corners give the box, in the
coordinates of the `nodes` section. A piece is a group of triangles that share vertices, so a wiper modelled into the trim
goes and the trim around it stays. The mesh file does not change, and Rigs of Rods still shows everything.

```
;rixof_cut mycar_trim.mesh -0.93 0.86 -0.66 -0.70 0.98 0.62
```

## Traction control limit

```
;rixof_tc_slip 0.05
```

The wheel slip at which traction control starts to hold back the driven wheels: a fraction from `0.01` to `1`. The lower
the number, the earlier it steps in. Without the line the limit is `0.25`, as in Rigs of Rods.

- It only changes the limit. Traction control itself is set up by the usual `TractionControl` line, and the player can
  switch it off.
- For a powerful road car that spins its wheels in every gear, try `0.02`–`0.05`. A drift car does not need the line.
- With this line, 10 m/s is added to the speeds that are compared, so a low limit does not strangle the car when it moves
  off.

## Mud tyres

```
;rixof_mud_tyres 1.8
```

How hard the tread can push against mud: a factor from `0.3` to `3`, where `1` is a road tyre and the value without the
line. For an off-road car with a coarse tread try `1.5`–`2`.

- It works in the mud of a map only. Asphalt, gravel, grass, sand and snow stay as they are.
- Tyres are half of it. What gets a car through deep mud is ground clearance, drive on all wheels and locked differentials:
  give the axles a locked mode in the `axles` section, for example `d(sol)`.

## Sliding broadside

```
;rixof_side_slide <from> <to> <loss>
;rixof_side_slide 12 18 0.35
```

In Rigs of Rods a sliding tyre grips harder the faster it slides. A low car with sticky tyres that is thrown broadside at
80–100 km/h trips over its own wheels and rolls on flat asphalt. With this line the tyres let go instead.

- `from` and `to` are the speed of a wheel across the car, in metres per second. Up to `from` nothing changes; from `to` on
  the tyre has lost the whole share.
- `loss` is the share of the grip that is lost, from `0` to `0.8`.
- Only the speed across the car counts: wheelspin, braking and turned front wheels do not trigger it, so an ordinary drift
  feels the same as before.
- It works on hard ground, and only in the version of the car whose file has the line. Remove the line to get the old
  behaviour back.

## Low range and part-time 4x4

Low range is a standard section of Rigs of Rods, `transfercase`. The player switches it in the drivetrain menu, and the gauges
show an `L` next to the gear.

```
transfercase
<rear axle>, <front axle or -1>, <2WD allowed>, <low range in 2WD>, <ratio> [, <ratio> ...]
```

| Example | Car |
| --- | --- |
| `2, 1, 0, 0, 2.62` | permanent 4WD with a low range |
| `2, 1, 1, 0, 1.94` | 2WD or 4WD, low range only in 4WD |
| `1, -1, 1, 1, 2.08` | driven rear axle, low range, no 4WD |
| `1, -1, 1, 1, 1.32, 4.3` | two low ranges, one after the other |

- The axles are numbered as in the `axles` section, from 1. High range (`1.0`) is always there and need not be written.
- Without a front axle (`-1`) the axles that `interaxles` links to the first one stay driven. A lorry whose twin rear wheels are
  written as a left and a right "axle" keeps all four wheels and its differential.
- A car with switchable 4WD appears in 2WD. Add the line `;rixof_start_4wd` and it appears in 4WD.

## Motorcycle

```
;rixof_bike [max lean] [node] [node]
```

The vehicle stands on two wheels and leans into turns; no hidden side wheels are needed. The number is the deepest lean
in degrees, from `15` to `60`, `45` without a number.

The two nodes are the steering axis: both lie on it and belong to the frame and to the fork. With them the bars, the fork
and the front wheel are drawn turned further in a lean, for example `;rixof_bike 52 10 11`. A leaning bike turns on a few
degrees of its front wheel, which nobody sees. Only the picture changes, not the physics.

- The steering input asks for a lean. The front wheel first turns a little the other way, the bike falls into the turn,
  and the turn holds it up. At walking pace the rider puts the feet down and steers like a bicycle.
- When the rear tyre begins to slide, the rider leans less. After a hard crash the bike lies on its side; the player
  opens the throttle or steers, and the rider picks it up.
- The first two wheels of the file are used, one behind the other. Steering is done with `hydros`, as in any other truck.
- The tyres decide how deep it really goes: a lean of 45° needs a friction of more than `1` (the second number of
  `set_node_defaults` before the wheels). Put the axle nodes close together, 14 cm apart or so: a narrow
  tyre tips over its edge more easily.
- Put most of the mass at the height of the rider's hips. A bike with all its mass at the bottom leans slowly.
- Remove side wheels and the beams that carried them.
- Open-air cockpit acoustics and camera (`;rixof_open_cockpit`) are enabled automatically for `;rixof_bike` vehicles.

## Open cockpit

```
;rixof_open_cockpit [1|0]
```

Marks the vehicle as having an open-air cockpit without enabling two-wheel motorcycle lean physics. Useful for motorcycles
without `;rixof_bike`, ATVs, buggies, karts, convertibles, open tractors, and boats.

- Engine and exhaust audio stay full-volume and unmuffled when looking forward in first-person view (no sudden loudness jump when looking back).
- Disables leaning out of an imaginary side window when turning the camera backward.
- Allows symmetric head rotation left and right (`±163°`) and enables open-air first-person camera dynamics.
- Skips enclosed-cabin winter windscreen frost simulation.
- Enabled automatically when `;rixof_bike` is present; write `;rixof_open_cockpit 0` only if an enclosed cabin motorcycle/trike explicitly needs closed-cabin acoustics.

## Body zones

```
;rixof_zone <zone>: mesh.mesh, other.mesh, prefix*
```

Says which part of the car a mesh belongs to. Rixof uses this for opening panels, damage and the cabin light. Without
these lines it goes by the names of the meshes and by their forsets.

Zones: `body`, `hood`, `trunk`, `front_bumper`, `rear_bumper`, `door_left`, `door_right`.

- Write the full mesh name with `.mesh`. Upper and lower case do not matter.
- `prefix*` takes every mesh whose name starts with the prefix.
- Several lines for one zone add up. If a mesh fits several zones, the first one in the file counts.
- A mesh named here is never guessed; the others still are.

```
;rixof_zone door_left: mycar_door_l.mesh, mycar_door_l_glass.mesh, mycar_mirror_l*
;rixof_zone hood: mycar_hood.mesh, mycar_hood_scoop.mesh
```

## Smooth damage

```
;rixof_smooth_body [0..2]
```

Changes how the body meshes follow the nodes in a crash. Normally a vertex belongs to three nodes, and neighbouring
vertices can belong to different ones: that is where sharp creases and holes come from. With this line a vertex follows
its eight nearest nodes, so the panel bends as one sheet.

The value sets how strongly shortened metal wrinkles: 0 - not at all, 1 - the default, 2 - twice as much.

Hard things do not stretch. Every separate piece of a mesh up to 40 cm long (a lamp, a handle, a mirror, a number plate)
moves with the metal around it and keeps its shape. Pieces up to 90 cm give a little. Flat
panels longer than 40 cm (a door lining, the plate of a badge) bend with the metal. Glass keeps its shape at any size:
it is every mesh whose material is `flexmesh_transparent` or `mesh_transparent` in `managedmaterials`. Nothing has to be
set up for this, but a lamp must not share vertices with the wing around it.

Big flat triangles are cut into smaller ones when the car loads (edges longer than 20 cm), so that a coarse inner panel
bends together with the paint instead of poking through it.

It applies to all `flexbodies` of the vehicle except the tyres. The line does not change the physics: how much the car
crumples depends on its nodes and beams.

### A crash structure for a new car

`tools/vehicles/crash_cage.py` builds the nodes and beams for a car with the common Rixof skeleton, that is, with the
same node numbers and node names in comments as Sever 107:

```
python3 tools/vehicles/crash_cage.py car.truck --hood hood.rormesh --trunk trunk.rormesh --mass 1200 -o out.truck
```

It adds crush zones to the nose and the tail, soft door skins, and a hood and a boot lid laid on their real meshes, and
writes `;rixof_smooth_body`. The strength comes from the mass. The meshes must be uncompressed `.rormesh` files. Always
start from the original file: the tool refuses its own output.

| Option | Meaning |
|---|---|
| `--front`, `--rear` | how hard a crash slows the car, in g; a lower value means a softer nose or tail |
| `--growth` | how much stronger the area by the front axle is than the nose |
| `--side`, `--door-height` | how hard the doors resist and at what height they give way |
| `--hood-hinge front` | the hood opens forwards |
| `--trunk` | takes several meshes: give a hatchback the lid and its glass |
| `--lid-hinge roof` | the lid hangs from the roof, as on a hatchback; the default is `deck` |
| `--row` | where the row between the nose (0) and the front axle (1) stands; bring it closer to the nose (`.28`) on a car with a long one |
| `--bumper` | force in kN that tears a bumper off; its mounts then also hold on to the nose and the tail, and its middle can be dented. Without it the mounts stay as they were |
| `--shell` | closes the whole skin with contact triangles: nose, hood, wings, glass, roof, boot lid, tail, doors down to the sill. Without it the corners of another car get in through the gaps of the skin and hook there. Check with `tests/test_cars_come_apart.gd -- car.truck` |
| `--front-bumper`, `--rear-bumper`, `--body` | lists of the outer meshes of each bumper and of the rest of the car. Each bumper then gets 19 nodes of its own along its real shape, beams, mounts and contact triangles: it dents by itself on a kerb or a pole while the frame stays whole. The ends of the frame move behind the bumpers, the sills reach down to their visible lower edge and the boot lid gets its rear face. Use together with `--shell` |
| `--bumper-weight`, `--crush-weight` | weight of one node of a bumper (1.6 kg) and of one node of the rows that crumple (3.5 kg); less for a light car. With bumper shapes the tool also sets `set_default_minimass` to 1: with a larger value the game lifts every light node to it and the car becomes heavier than written, so compare `get_total_mass_kg()` before and after |
| `--spine`, `--tail-spine` | share of `--front` and `--rear` that runs in beams straight from the nose or the tail to the axle. Without them the first row slips through the second one: the nose gives way by 8 cm at one speed and by 40 cm at a slightly higher one, and the cars hook into each other |
| `--frame` | a regular expression: these meshes (floor, wheel arches) stay on the frame and are not pushed out from under the car |
| `--hood-yield` | how hard the hood is to bend, in weights of the car; the default is `.55` |
| `--lid-mount` | force in kN that tears the boot lid off its hinges; the default is `95` |
| `--balance` | keep the centre of mass where it was, front to back: the car then slides and brakes as before |

Doors that open (nodes named `door_L_*`, `door_R_*`) get their soft skin inside their own frame and still open. The sides
also get collision triangles. The mass of the new nodes is taken from the floor, so the car keeps its weight. Sever 107
and Kurogane S86 are built this way.

`godot_project/tests/crash_bench.gd` then drives the car into a wall, a pole, a low barrier and so on, takes pictures
and prints how far it crumpled. The command is at the top of the file.

### A crash structure for a car with its own skeleton

`tools/vehicles/crash_skin.py` is for all other cars. The frame and the suspension stay as they are; a short JSON file
says where the sheet metal is:

```
python3 tools/vehicles/crash_skin.py car.truck car.json --meshes car/meshes -o out.truck
```

| Key | Meaning |
|---|---|
| `mass`, `donors` | the mass of the car in kg, and the heavy nodes that give up mass for the new ones |
| `limits` | existing beams that must bend earlier: by a range of x (`box`) or by nodes |
| `sheets` | the nose, the wings, the doors, the tail: rows of points, each one a node number, new coordinates or `null` |
| `lid` | a hood of nine nodes: the tool lays it on its mesh, hinges it and supports it |

In a sheet, `skin` says how hard it bends and `push` how hard it gives way, both in weights of the car. `back` lists the
nodes it leans on, `free` is for doors and tailgates, `mirror` repeats the sheet on the other side. Every sheet gets
contacts and collision triangles, so a pole or another car hits it. For a door that opens give `swing` (two hinge nodes and
the angle): the sheet then leans only on nodes the door does not come nearer to, otherwise it would bend itself.
`"limits": false` keeps the general `limits` away from a sheet.

The old collision triangles right behind a new sheet are removed, otherwise they would push it out of shape. If the nodes
of the car have no weight of their own and the mass is only in `globals`, give the tool their weights with `--weights` and
set `dry`, the share of the mass that stays in `globals`; `kg` is the weight of one new node. `forsets` hangs meshes that
touch each other on the same nodes, so that no gap opens between a roof and a windscreen. A point may also be written as
the coordinates of a node that is already there: one description then fits several versions of a car whose numbers differ.

The full list of keys is at the top of the tool;
`tools/vehicles/crash/kurogane_k250.json` (a pickup)
and `furgon4x4.json` (a van with five doors) are complete examples.

## Instrument panel

```
;rixof_gauge_panel <material>: <lamp>, <lamp> ...
```

The mesh with this managed material becomes an instrument panel. The lamps are named in the order of their cells in the
texture: `left`, `right`, `low`, `high`, `fog`, `parking`, `abs`, `tc`, `engine`, `oil`, `battery`, `temp`, `fuel`,
`door`, `4wd`, `4lo`; 16 at most. A lamp is lit only while there is a reason for it. `abs` and `tc` are lit when the
system is switched off and flash while it works. When the ignition is switched on, the warning lamps light up for a
moment as a check. With the headlights on, the dials glow.

You do not have to draw the panel. The tool makes the texture, the mesh and the lines in the `.truck` file, needles
included:

```
python3 tools/vehicles/gauge_panel.py car.truck panel.json --mesh meshes/panel.rormesh --texture textures/panel.png
```

The JSON file holds the outline of the panel, the dials, the places of the lamps, of the gear display and of the trip
counter. See the top of the tool and `tools/vehicles/panels/kurogane_k250.json`. Add the new mesh to `meshes` in
`vehicle.json`, in every configuration. In Rigs of Rods the panel is an ordinary texture with working needles.

## Exchangeable parts

```
;rixof_slot <slot id>, <English name>, <Russian name>
;rixof_part <slot id>, <part id>, <English name>, <Russian name>, <item>, <item> ...
;rixof_fitted <slot id>=<part id>, <slot id>=<part id> ...
```

Every slot becomes a category on the STYLING tab of the configurator. The player swaps the parts on the live car, and the
choice is saved with the vehicle.

- `rixof_slot` comes before the parts of that slot. The order in the file is the order on the screen.
- The first part of a slot is the stock one, unless `rixof_fitted` names another. This way two versions of a car can
  share one list of parts and differ only in what is fitted.
- Fields are separated by commas, so names cannot contain them.
- The Russian name may be left empty; the English one is then used. The comma stays.

### Everything is in the archive of the mod

Parts need no changes in the game. A new vehicle brings its bumpers, rims and liveries in its own zip, and they appear in
the configurator as soon as the zip is imported:

```
mycar.zip
├── mycar.truck               the lines ;rixof_slot, ;rixof_part, ;rixof_fitted
├── mycar.material            or the managedmaterials section
├── mycar_body.mesh
├── mycar_bumper.mesh         stock part
├── mycar_bumper_race.mesh    exchangeable parts: meshes of flexbodies or props
├── mycar_rim_mesh.mesh       another rim, named only in wheel:
├── mycar_paint.png
└── mycar_livery_race.png     a livery, named only in tex:
```

- File names in the lines are the names of the files in the zip, without folders.
- Every file named by a part must be in the zip. A mesh that is missing is simply not drawn.
- The parts belong to the vehicle that names them. Parts from another zip cannot be added to it.
- Changing a part changes the look, the seats and the place of the smoke. Mass, engine and suspension stay those of the
  `.truck`; a version with other physics is a second `.truck` in the same zip.

### Items of a part

| Item | Meaning |
|---|---|
| `spoiler.mesh` | a mesh of the `flexbodies` or `props` section, shown while the part is fitted |
| `wheel:rim2.mesh` | the rim mesh for all wheels. The size and the axes must match the stock rim |
| `tex:material=file.png` | another texture of a managed material, for liveries |
| `seat:name=0 -0.03 -0.02 22` | moves a seat of the [`occupants`](OCCUPANTS.md) section: right, up, forward in metres, then the backrest angle in degrees (optional) |
| `exhaust:2.136 0.289 0.495` | the end of a tailpipe of this part, in the coordinates of the `nodes` section. The smoke comes from there. Two pipes are two items |
| `-` | nothing: no spoiler, stock livery |

A part can have several items.

### Meshes

- List every mesh of every part in `flexbodies` (or `props`) with its own forset. A spoiler whose forset is on the boot
  lid opens with it.
- One mesh may belong to several parts.
- A mesh that no part names is always shown.
- A steering wheel can be exchanged too. It is a prop, and the driver's hands go to the rim that is shown.

### Exhaust pipes

Without `exhaust:` the smoke comes from the nodes of the `exhausts` section, whatever pipe is fitted. When pipes can be
exchanged, give each of them its `exhaust:` items. For a vehicle with one exhaust that cannot be changed, but whose nodes
are not at the end of the pipe, write one line for the whole vehicle:

```
;rixof_exhaust 2.136 0.289 0.495, 2.136 0.289 -0.495
```

If the pipes and the rear bumper can both be exchanged, look at every combination: the pipe has to come out of each
bumper.

### Colour

In textures given with `tex:` and in the textures of rims, the alpha channel is the paint mask. Opaque areas take the
colour chosen by the player, transparent areas keep their own.

### Example

```
;rixof_slot hood, Hood, Капот
;rixof_part hood, stock, Stock, Заводской, mycar_hood.mesh
;rixof_part hood, scoop, Scoop, С воздухозаборником, mycar_hood_scoop.mesh

;rixof_slot spoiler, Spoiler, Спойлер
;rixof_part spoiler, none, None, Нет, -
;rixof_part spoiler, wing, Wing, Крыло, mycar_wing.mesh, mycar_wing_mounts.mesh

;rixof_slot wheels, Wheels, Диски
;rixof_part wheels, stock, Stock, Заводские, wheel:mycar_rim.mesh
;rixof_part wheels, mesh, Mesh, Сетка, wheel:mycar_rim_mesh.mesh

;rixof_slot exhaust, Exhaust, Выхлоп
;rixof_part exhaust, stock, Stock, Заводской, mycar_pipe.mesh, exhaust:2.14 0.29 0.42
;rixof_part exhaust, twin, Twin, Двойной, mycar_pipe_twin.mesh, exhaust:2.18 0.29 0.42, exhaust:2.18 0.29 -0.42

;rixof_slot livery, Livery, Ливрея
;rixof_part livery, none, None, Нет, -
;rixof_part livery, race, Race, Гоночная, tex:mycar_paint=mycar_livery_race.png

;rixof_fitted spoiler=wing, wheels=mesh
```

## Glowing brake discs

*Available in Rixof 1.7 and later.*

```
;rixof_brakes <all|front|rear|wheel_index> <disc|drum|none> [radius] [offset] [caliper|nocaliper] [thickness]
```

Places glowing brake discs or drums (and optional calipers) inside the wheels of any vehicle — cars, motorcycles,
six-wheel trucks or trailers. As the brakes heat up under hard braking, the outer friction ring glows from dull cherry
red to bright orange and cools again in air, rain, puddles, snow or water.

Without this line, brake heat, fade, smoke and steam still work on every braked wheel; built-in vehicles receive discs
automatically, while mod vehicles keep their own wheel meshes unless they ask for discs with `;rixof_brakes`.

| Value | Meaning |
|---|---|
| `all`, `front`, `rear`, or `0`, `1`, ... | which wheels the line applies to (zero-based wheel index) |
| `disc`, `drum`, `none` | vented brake disc, inner drum, or hide the disc on those wheels |
| `radius` | disc radius in metres (`0` chooses automatically from the wheel radius) |
| `offset` | position along the wheel hub from inner (`0.0`) to outer (`1.0`), default `0.42` |
| `caliper`, `nocaliper` | draw or hide the brake caliper (use `nocaliper` when the vehicle already models its own calipers) |
| `thickness` | disc thickness in metres (optional) |

Several lines may be combined; later lines override earlier ones for matching wheels:

```
;rixof_brakes all disc 0.19 0.46 nocaliper
;rixof_brakes rear drum 0.15 0.38
```

- When a vehicle already has its own caliper meshes (with `caliper` in the mesh name), leaving out `caliper`/`nocaliper`
  automatically hides the generated caliper so only the glowing disc is drawn.
- On a motorcycle with `;rixof_bike`, an offset around `0.70` places the rotor neatly beside the spoked hub.
- When rotor temperatures climb past 560 °C, heat soak into the caliper boils the brake fluid (temporary vapour lock) until the brakes cool down.
- The discs follow the wheel hub and also glow in instant replays.

## Custom digital instrument screens

*Available in Rixof 1.7 and later.*

```
;rixof_dash_screen <material> [preset=scooter|sport|ev|compact] [accent=#rrggbb] [bg=#rrggbb] [max_speed=N] [max_rpm=N] [redline=N] [units=kmh|mph] [uv=u0,v0,u1,v1] [rotate=0|90|180|270] [flip_x=0|1] [flip_y=0|1]
```

Turns any material on a flexbody or prop into a crisp, resolution-independent vector digital instrument cluster (zero extra viewports, 1 draw call, works in cockpit, free camera, photo mode and instant replays). Several lines may be added for multi-screen vehicles.

| Option | Meaning |
|---|---|
| `preset` | Layout: `scooter` (vertical/square OLED: headlights, brake, `D/S+/R/P` mode badge, large speed, power/regen bar, 8-cell battery + %), `sport` (16-segment RPM shift bar, speed, gear box, telltales, fuel/battery), `ev` (speed, `P R N D` column, power/regen, battery %), `compact` (minimal speed, gear, energy bar) |
| `accent`, `bg` | Hex accent and background colours (default `#38d9ff` on `#030406`) |
| `max_speed`, `max_rpm`, `redline` | Optional scale overrides for power/RPM bar and shift flash |
| `units` | `kmh` (default) or `mph` |
| `uv` | Explicit `u0,v0,u1,v1` UV rectangle; when omitted, the submesh's UV bounds are auto-fitted to `[0..1]×[0..1]` |
| `rotate`, `flip_x`, `flip_y` | Orientation adjustments (`0`, `90`, `180`, `270` degrees) |

Example (electric scooter handlebar OLED):

```
;rixof_dash_screen imRenderDash preset=scooter max_speed=45 accent=#38d9ff
```

- Automatically powers off when the ignition is off or the battery is dead, dims smoothly with low battery voltage, and switches to `S+` when EV controller unlock is active.

## Headlight modes & tow rope points

*Available in Rixof 1.7 and later.*

```
;rixof_headlight_modes 1
;rixof_tow_points <front_node> <rear_node>
```

- `;rixof_headlight_modes <1|2>`: overrides auto-detected headlight stages (`1` = direct `OFF <-> ON` single toggle; `2` = `OFF -> LOW -> HIGH -> OFF`). By default Rixof auto-detects single-mode vehicles (single front lamp or `'h'`-only mods) so the road beam lights immediately on the first press.
- `;rixof_tow_points <front_node> <rear_node>`: optional explicit node indices for the front and rear quick tow rope eyes. When omitted, Rixof automatically picks the centered front and rear structural chassis nodes.

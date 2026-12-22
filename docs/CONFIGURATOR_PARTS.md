# Zones and exchangeable parts in a .truck file

Optional lines for mod authors. They start with `;`, so Rigs of Rods reads them as comments and the file keeps
working there. Vehicles without them behave as before: Rixof guesses the panels from mesh names and forsets.

## Zones

    ;rixof_zone <zone>: mesh.mesh, other.mesh, prefix*

Says which part of the car a mesh belongs to. Zones: `body`, `hood`, `trunk`, `front_bumper`, `rear_bumper`,
`door_left`, `door_right`. `prefix*` takes every mesh whose name starts with the prefix. A mesh named here is
never guessed. Several lines for one zone add up.

## Parts

    ;rixof_slot <slot id>, <English name>, <Russian name>
    ;rixof_part <slot id>, <part id>, <English name>, <Russian name>, <item>, <item> ...

    ;rixof_fitted <slot id>=<part id>, <slot id>=<part id> ...

Each slot becomes a category of the STYLING tab, and the player swaps its parts on the live car. The first part
of a slot is the stock one, unless `rixof_fitted` names another for this truck file. Names must not contain commas. Items:

| Item | Meaning |
|---|---|
| `spoiler.mesh` | a mesh of the `flexbodies` or `props` section, shown while the part is fitted |
| `wheel:rim2.mesh` | rim mesh for all wheels; it must have the size and axes of the stock rim |
| `tex:material=file.png` | texture of a managed material, for liveries |
| `seat:name=0 -0.03 -0.02 22` | moves a seat of the [`occupants`](OCCUPANTS.md) section: right, up, forward in metres, then the backrest angle (optional) |
| `-` | nothing (no spoiler, stock livery) |

Every mesh of every part is listed in `flexbodies` with its own forset, so a spoiler bound to the boot lid opens
with it. A mesh may be used by several parts. Meshes that no part names are always shown.
A steering wheel can be swapped as well: it is a prop, and the driver's hands go to the rim that is shown.

In textures used by `tex:` and on rims, alpha is the paint mask: opaque takes the colour chosen by the player,
transparent keeps its own.

Example:

    ;rixof_zone hood: mycar_hood.mesh, mycar_hood_scoop.mesh
    ;rixof_slot hood, Hood, Капот
    ;rixof_part hood, stock, Stock, Заводской, mycar_hood.mesh
    ;rixof_part hood, scoop, Scoop, С воздухозаборником, mycar_hood_scoop.mesh

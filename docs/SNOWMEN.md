# Snowmen on a map

([по-русски](SNOWMEN.ru.md))

In winter the game can put snowmen on your map. List them in its `terrain.json`:

```json
"snowmen": [
	{"at": [876, 584], "yaw": -150, "kind": "classic"},
	{"at": [1010, 170, 1004], "yaw": 30, "kind": "kid", "size": 1.1}
]
```

| Key | Meaning |
|---|---|
| `at` | Place on the map in metres: `[x, z]`, or `[x, y, z]` where there is something overhead, such as a bridge or a roof. The snowman always stands on the ground or the slab under that point |
| `yaw` | Where it looks, in degrees: 0 is along +z, 90 along +x. Default 0 |
| `kind` | One of the kinds below. Default `classic` |
| `size` | 0.4 to 2.5, default 1 (a three-ball snowman is then about 1.7 m tall) |

Kinds: `classic` (bucket and broom), `hat`, `scarf`, `warm` (hat and scarf), `gent` (top hat), `newyear`, `racer` (helmet), `beach` (straw hat and shades), `plain`, `kid` (two balls), `cone` (two balls and a traffic cone).

Good to know:

- They stand only in winter. When the player switches to summer they melt in about two minutes.
- A broken one is built anew after 45 seconds, once nobody is within 110 m of it.
- Up to 96 snowmen fit in a world, those built by the player included.
- An empty list, `"snowmen": []`, means there are none.
- In multiplayer every player has their own: a snowman you break still stands for the others.

Players can build snowmen themselves on any map: Garage → Props → Snowman.

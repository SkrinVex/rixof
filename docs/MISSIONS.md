# Rixof missions (AngelScript)

Missions run only in **MISSIONS** mode (map selector → MODE). Free roam never shows
mission markers or runs scripts.

A mission is one AngelScript file (`.as`, UTF-8). The game looks for missions in:

| Folder | Shown on |
|---|---|
| `res://missions/` (built into the game) | every map |
| `<map mod folder>/missions/` | that map |
| `user://missions/` | every map |
| `user://missions/<map id>/` | that map |

`user://` is the game's data folder:
- Windows: `%APPDATA%\Godot\app_userdata\Rixof`
- Linux: `~/.local/share/godot/app_userdata/Rixof`
- Android: the app's internal storage.

## Header

The first comment lines describe the mission. `@mission` is required.

```angelscript
// @mission
// @order: 10
// @title: Lake loop
// @title_ru: Круг у озера
// @desc: Three laps around the lake.
// @desc_ru: Три круга вокруг озера.
```

## Callbacks

| Function | When |
|---|---|
| `void onStart()` | Once, when the player presses START. The car is repaired and stopped where it stood. |
| `void onUpdate(float dt)` | Every frame. `dt` is game seconds; it is 0 while paused, and slow motion makes it smaller. |
| `void onCheckpoint(int id)` | The car entered a checkpoint. When a "next" checkpoint is set, only that one triggers. |
| `void onAbort()` | Optional. The player left the mission. |

A call that runs longer than 60 ms is aborted, so an endless loop cannot freeze the game.

## API

### Text and HUD

| Function | Does |
|---|---|
| `void print(const string &in)` | Writes to the log. |
| `string t(const string &in en, const string &in ru)` | Returns the text for the game language. |
| `bool isRussian()` | True when the game language is Russian. |
| `void message(const string &in, float seconds)` | Big centred message. |
| `void setObjective(const string &in)` | Main line of the mission HUD. |
| `void setStatus(const string &in)` | Small line under it. |

### Time and results

| Function | Does |
|---|---|
| `float missionTime()` | Game seconds since start. |
| `void startTimer()`, `void stopTimer()`, `float timer()` | The HUD stopwatch. |
| `void showCountdown(float limit)` | The HUD shows `limit - timer()` instead. |
| `void setScore(float)` | Shows SCORE on the HUD. |
| `void setMedals(float gold, float silver, float bronze, bool lowerIsBetter)` | Medal limits for `finish`. |
| `float bestResult()` | The player's best result for this mission, or −1. |
| `void finish(bool success, float result, const string &in text)` | Ends the mission and shows the result screen. `result` is compared with the medal limits and the record. |

### The car and the world

| Function | Does |
|---|---|
| `vector3 playerPos()`, `vector3 playerDir()`, `vector3 playerVelocity()` | Position, forward direction and velocity (m/s). |
| `float speedKmh()` | Speed in km/h. |
| `float driftAngle()` | Degrees between heading and travel; 0 when slow, spun past 90° or reversing. |
| `int damage()` | Damage since start: deformed beams, plus 3 for each broken beam. |
| `bool isWinter()` | Winter mode is on. |
| `float groundY(float x, float z)` | Height of the drivable surface. |
| `bool isRoad(const vector3 &in)` | Asphalt or concrete under that point. |
| `float waterLevel()` | Water height, or −1e6 when the map has no water. |
| `array<vector3>@ makeRoute(const vector3 &in from, const vector3 &in dir, int count, float spacing)` | A drivable route of `count` points about `spacing` m apart. It avoids water, buildings and steep slopes, and prefers roads. |
| `vector3 findHighPoint(const vector3 &in from, float radius)` | The highest open ground within `radius`. |
| `void resetCar()` | Puts the car back at the start, repaired. |
| `float random(float a, float b)` | A random number from `a` to `b`. |

### Checkpoints

Checkpoints are light columns in the world and pins on the minimap. The next one also
gets a direction arrow on the HUD.

| Function | Does |
|---|---|
| `int addCheckpoint(const vector3 &in pos, float radius)` | Adds a checkpoint and returns its id. |
| `void setNextCheckpoint(int id)` | Highlights this checkpoint; only it triggers. |
| `void removeCheckpoint(int id)` | Removes one checkpoint. |
| `void clearCheckpoints()` | Removes all checkpoints. |

### Built-in script features

These come from the AngelScript SDK add-ons:
- `string`, with `formatFloat` and `formatInt`
- `array<T>`
- math: `sin`, `cos`, `sqrt`, `abs`, `floor`, …
- `min`, `max`, `clamp` for `float` and `int`
- `vector3`, with `x`, `y`, `z`, `length()`, `+`, `-` and `*`

## Example

```angelscript
// @mission
// @title: Two flags
// @title_ru: Два флажка

int a, b;

void onStart()
{
    vector3 p = playerPos();
    a = addCheckpoint(p + playerDir() * 100.0, 6.0);
    b = addCheckpoint(p - playerDir() * 100.0, 6.0);
    setNextCheckpoint(a);
    setMedals(20, 30, 45, true);
    setObjective(t("Touch both flags", "Коснитесь обоих флажков"));
    startTimer();
}

void onCheckpoint(int id)
{
    removeCheckpoint(id);
    if (id == a) {
        setNextCheckpoint(b);
    } else {
        finish(true, timer(), t("Time: ", "Время: ") + formatFloat(timer(), "", 0, 1));
    }
}
```

The built-in missions in `godot_project/missions/` are complete examples.

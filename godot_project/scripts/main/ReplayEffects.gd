class_name ReplayEffects
extends RefCounted
## Everything TireEffects drew, with the time it appeared: smoke, dust, exhaust, sparks, clods, water, flames, skid marks, puddles,
## splinters; and the hour on the clock and the weather. A particle is written down once, when it is born, with its random numbers; its path after that is always the
## same, so the replay lets a second TireEffects live through it again from any moment (TireEffects.play()).

enum Kind { PUFF, SPARK, CLOD, DROP, FLAME, FIRE, SPLASH }
const MAX_SKIDS := 6000
const MAX_PUDDLES := 4000
const MAX_SHARDS := 480

static var max_events := 24000 if OS.has_feature("mobile") else 80000        # about 1 KB each
var main: Main
var now := -1.0                 # clock of the replay; below 0 nothing is recorded
var events: Array[Array] = []   # [time, Kind, particle as it was born]
var skids: Array[Array] = []    # [time, transform, custom, colour]
var puddles: Array[Array] = []  # [time, index, transform, custom]
var shards: Array[Array] = []   # [time, splinter as it was born, the live one]
var hours: Array[Array] = []    # [time, hour of the day]
var skies: Array[Array] = []    # [time, Weather.note()], ten a second while there is any weather
var drops := {}                 # vehicle without a described windscreen (id of its root) -> [[time, drops on its windows]]
var _trimmed := 0.0


func _init(owner: Main) -> void:
	main = owner


func clear() -> void:
	events.clear()
	skids.clear()
	puddles.clear()
	shards.clear()
	hours.clear()
	skies.clear()
	drops.clear()


## Once per frame, before the effects.
func tick() -> void:
	var t: float = main.replay._event_time()
	if t < 0.0 or t < now - 0.001:
		clear()
		_trimmed = 0.0
	var before := maxf(0.0, now)
	now = t
	if t >= 0.0 and (hours.is_empty() or hours[-1][1] != main.time_hours):
		hours.append([t, main.time_hours])
	if t >= 0.0 and (skies.is_empty() or t >= skies[-1][0] + 0.1 and (main.weather.any() or skies[-1][1][Weather.ANY] > 0.0)):
		if not skies.is_empty() and skies[-1][1][Weather.ANY] <= 0.0:
			skies.append([before, skies[-1][1]])      # it was calm up to here
		skies.append([t, main.weather.note()])
	if t < _trimmed + 2.0:
		return
	_trimmed = t
	var old := first_after(events, t - main.replay.length - 4.0)
	old = maxi(old, events.size() - max_events)
	if old > 0:
		events = events.slice(old)
	hours = _since(hours, t - main.replay.length - 4.0)
	skies = _since(skies, t - main.replay.length - 4.0)
	for id: int in drops.keys():
		if is_instance_id_valid(id):
			drops[id] = _since(drops[id], t - main.replay.length - 4.0)
		else:
			drops.erase(id)
	if skids.size() > MAX_SKIDS:
		skids = skids.slice(skids.size() - MAX_SKIDS)
	if shards.size() > MAX_SHARDS:
		shards = shards.slice(shards.size() - MAX_SHARDS)
	if puddles.size() > MAX_PUDDLES:
		# Of the older half only how large each puddle got.
		var last := {}
		for p in puddles.slice(0, MAX_PUDDLES >> 1):
			last[p[1]] = p
		var kept: Array[Array] = []
		kept.assign(last.values())
		kept.append_array(puddles.slice(MAX_PUDDLES >> 1))
		puddles = kept


func add(kind: Kind, item: Dictionary) -> void:
	if now >= 0.0:
		events.append([now, kind, item.duplicate()])


func hour_at(time: float) -> float:
	return main.time_hours if hours.is_empty() else hours[maxi(0, first_after(hours, time) - 1)][1]


## What Weather.show() needs for that moment, between two notes.
func weather_at(time: float) -> PackedFloat32Array:
	if skies.is_empty():
		return main.weather.note()
	var i := first_after(skies, time)
	if i == 0 or i == skies.size():
		return skies[maxi(0, i - 1)][1]
	return Weather.between(skies[i - 1][1], skies[i][1], (time - skies[i - 1][0]) / (skies[i][0] - skies[i - 1][0]))


func note_drops(id: int, wet: float) -> void:
	if now < 0.0:
		return
	var list: Array[Array] = drops.get_or_add(id, [] as Array[Array])
	if list.is_empty() and wet > 0.0 or not list.is_empty() and absf(list[-1][1] - wet) > (0.02 if wet > 0.0 else 0.0):
		list.append([now, wet])


func drops_at(id: int, time: float) -> float:
	var list: Array[Array] = drops.get(id, [] as Array[Array])
	var i := first_after(list, time)
	return 0.0 if i == 0 else list[i - 1][1]


## Without what is older than that time; the last entry before it still holds then.
static func _since(list: Array[Array], time: float) -> Array[Array]:
	var old := first_after(list, time) - 1
	return list.slice(old) if old > 0 else list


## Index of the first entry later than that time.
static func first_after(list: Array[Array], time: float) -> int:
	var lo := 0
	var hi := list.size()
	while lo < hi:
		var mid := (lo + hi) >> 1
		if list[mid][0] <= time:
			lo = mid + 1
		else:
			hi = mid
	return lo

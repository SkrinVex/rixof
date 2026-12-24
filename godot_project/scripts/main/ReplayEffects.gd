class_name ReplayEffects
extends RefCounted
## Everything TireEffects drew, with the time it appeared: smoke, dust, exhaust, sparks, clods, flames, skid marks, puddles,
## splinters; and the hour on the clock. A particle is written down once, when it is born, with its random numbers; its path after that is always the
## same, so the replay lets a second TireEffects live through it again from any moment (TireEffects.play()).

enum Kind { PUFF, SPARK, CLOD, DROP, FLAME, FIRE }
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
var _trimmed := 0.0


func _init(owner: Main) -> void:
	main = owner


func clear() -> void:
	events.clear()
	skids.clear()
	puddles.clear()
	shards.clear()
	hours.clear()


## Once per frame, before the effects.
func tick() -> void:
	var t: float = main.replay._event_time()
	if t < 0.0 or t < now - 0.001:
		clear()
		_trimmed = 0.0
	now = t
	if t >= 0.0 and (hours.is_empty() or hours[-1][1] != main.time_hours):
		hours.append([t, main.time_hours])
	if t < _trimmed + 2.0:
		return
	_trimmed = t
	var old := first_after(events, t - main.replay.length - 4.0)
	old = maxi(old, events.size() - max_events)
	if old > 0:
		events = events.slice(old)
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

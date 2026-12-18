extends Node

## Native-mobile list behaviour for EVERY ScrollContainer in the UI (garage, tuning menu, settings, Mod Hub,
## multiplayer, about, compatibility report, commands / mechanism panel, couplers, tyres, dummies...).
##
## Main._input() forwards pointer events here before the GUI sees them. A press that lands inside a scroll
## container is held back (the GUI does not see it yet) and classified:
##   * tap   - released before moving SLOP px      -> the press + release are replayed to the GUI (button fires)
##   * swipe - moved SLOP px, axis locked on the dominant direction:
##       vertical   -> the innermost vertically scrollable container scrolls (with inertia on release);
##                     the button underneath never sees a press, focus never moves
##       horizontal -> a horizontal slider under the finger gets the press replayed and drags normally;
##                     otherwise the innermost horizontally scrollable container scrolls
##   * hold controls (meta "touch_hold", e.g. mechanism hold buttons): the press is delivered after
##     HOLD_DELAY_MS without movement (quick swipes scroll instead). If a held control is later dragged
##     vertically by HOLD_CANCEL_SLOP px the gesture turns into a scroll and the control gets a release first,
##     so a held mechanism always stops.
## Every touch index is tracked separately (multi-touch). Godot's emulated mouse events of the first finger are
## swallowed while the touch is held back and replayed together with it, so nothing ever double-fires.
## Idle cost is zero: _process runs only while a hold timer or a fling is active.

signal gesture_began()
signal scroll_started(sc: ScrollContainer)
signal gesture_ended()

const GROUP := &"touch_scroll"
const SLOP := 14.0                 # px in the 1280x720 canvas_items space (~2.5 mm on a phone)
const HOLD_DELAY_MS := 110
const HOLD_CANCEL_SLOP := 30.0
const VELOCITY_WINDOW_US := 100000
const FLING_MIN_SPEED := 120.0     # px/s
const FLING_MAX_SPEED := 5200.0
const FLING_FRICTION := 3.4        # 1/s exponential decay
const FLING_STOP_SPEED := 20.0
const MOUSE_ID := -1
const NATIVE_DEADZONE_OFF := 1 << 24

enum State { PENDING, SCROLL, PASS, HOLD, CANCELLED }

var enabled: bool = true
var last_distance: float = 0.0
var _gestures: Dictionary = {} # pointer id (touch index / MOUSE_ID) -> gesture Dictionary
var _flings: Array = []        # [{sc, vertical, v, pos}]
var _emu_swallow: bool = false
var _emu_down: bool = false   # native emulated left button currently down
var _emu_finger: int = -1
var _replaying: bool = false
var _emulate_mouse: bool = true

func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_process(false)
	_emulate_mouse = bool(ProjectSettings.get_setting("input_devices/pointing/emulate_mouse_from_touch", true))
	get_tree().node_added.connect(_on_node_added)
	for n in get_tree().root.find_children("*", "ScrollContainer", true, false):
		_register(n as ScrollContainer)

func _on_node_added(n: Node) -> void:
	if n is ScrollContainer:
		_register(n as ScrollContainer)

func _register(sc: ScrollContainer) -> void:
	if sc == null or sc.is_in_group(GROUP):
		return
	sc.add_to_group(GROUP)
	# Godot's own touch drag would scroll a second time from events that bubble up through PASS children.
	sc.scroll_deadzone = NATIVE_DEADZONE_OFF

func is_replaying() -> bool:
	return _replaying

func is_active() -> bool:
	return not _gestures.is_empty()

func reset() -> void:
	for id in _gestures.keys():
		var g: Dictionary = _gestures[id]
		if int(g["state"]) == State.HOLD:
			_cancel_delivered_press(g, g["last"])
	_gestures.clear()
	_flings.clear()
	_emu_swallow = false
	_emu_down = false
	_emu_finger = -1
	set_process(false)

func stop_flings() -> void:
	_flings.clear()

# ---------------------------------------------------------------------------------------------------------
# Input entry point. Returns true when the event was consumed (caller marks it handled).
# ---------------------------------------------------------------------------------------------------------
func handle_input(event: InputEvent) -> bool:
	if _replaying or not enabled:
		return false
	if event is InputEventScreenTouch:
		var st := event as InputEventScreenTouch
		if st.pressed:
			if _emu_finger == -1:
				_emu_finger = st.index
			if _gestures.has(st.index): # lost release (app switch): start over
				_gestures.erase(st.index)
			var g := _begin(st.index, st.position)
			if g.is_empty():
				return false
			g["touch"] = true
			g["emu"] = _emulate_mouse and _emu_finger == st.index
			return true
		var was_emu := _emu_finger == st.index
		if was_emu:
			_emu_finger = -1
		if not _gestures.has(st.index):
			return false
		return _end(st.index, st.position)
	if event is InputEventScreenDrag:
		var sd := event as InputEventScreenDrag
		if not _gestures.has(sd.index):
			return false
		return _move(sd.index, sd.position)
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return false
		if mb.device == InputEvent.DEVICE_ID_EMULATION:
			_emu_down = mb.pressed
			if mb.pressed:
				if _emu_gesture_holding_back() or not _hit_test(mb.position).is_empty():
					_emu_swallow = true
					return true
				return false
			if _emu_swallow:
				_emu_swallow = false
				return true
			return false
		if mb.pressed:
			if _gestures.has(MOUSE_ID):
				_gestures.erase(MOUSE_ID)
			var gm := _begin(MOUSE_ID, mb.position)
			if gm.is_empty():
				return false
			gm["touch"] = false
			gm["emu"] = false
			gm["device"] = mb.device
			return true
		if not _gestures.has(MOUSE_ID):
			return false
		return _end(MOUSE_ID, mb.position)
	if event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if mm.device == InputEvent.DEVICE_ID_EMULATION:
			return _emu_swallow
		if _gestures.has(MOUSE_ID):
			return _move(MOUSE_ID, mm.position)
	return false

func _emu_gesture_holding_back() -> bool:
	if _emu_finger == -1 or not _gestures.has(_emu_finger):
		return false
	var st := int((_gestures[_emu_finger] as Dictionary)["state"])
	return st != State.PASS and st != State.HOLD

# ---------------------------------------------------------------------------------------------------------
# Gesture state machine
# ---------------------------------------------------------------------------------------------------------
func _begin(id: int, pos: Vector2) -> Dictionary:
	var hit := _hit_test(pos)
	if hit.is_empty():
		return {}
	var caught := false
	for i in range(_flings.size() - 1, -1, -1):
		var f: Dictionary = _flings[i]
		if (hit["scrolls"] as Array).has(f["sc"]):
			caught = caught or absf(float(f["v"])) > 180.0
			_flings.remove_at(i)
	var ctrl: Control = hit["control"]
	var g := {
		"id": id, "state": State.PENDING, "start": pos, "last": pos,
		"t0": Time.get_ticks_msec(), "control": ctrl, "scrolls": hit["scrolls"],
		"hold": _is_hold_control(ctrl), "caught_fling": caught,
		"samples": [[Time.get_ticks_usec(), pos]], "target": null, "vertical": true, "rem": 0.0,
		"touch": false, "emu": false, "device": 0,
	}
	_gestures[id] = g
	last_distance = 0.0
	gesture_began.emit()
	if bool(g["hold"]):
		set_process(true)
	return g

func _move(id: int, pos: Vector2) -> bool:
	var g: Dictionary = _gestures[id]
	_add_sample(g, pos)
	var total: Vector2 = pos - (g["start"] as Vector2)
	var delta: Vector2 = pos - (g["last"] as Vector2)
	g["last"] = pos
	match int(g["state"]):
		State.PENDING:
			if total.length() < SLOP:
				return true
			last_distance = total.length()
			_decide(g, total)
			if int(g["state"]) == State.SCROLL:
				_apply_scroll(g, delta)
				return true
			return int(g["state"]) != State.PASS
		State.SCROLL:
			last_distance = maxf(last_distance, total.length())
			_apply_scroll(g, delta)
			return true
		State.HOLD:
			if absf(total.y) > HOLD_CANCEL_SLOP and absf(total.y) > absf(total.x) * 1.2:
				var sc := _scroll_for_axis(g["scrolls"], true)
				if sc != null:
					_cancel_delivered_press(g, pos)
					_start_scroll(g, sc, true)
					return true
			return false
		State.PASS:
			return false
	return true # CANCELLED

func _end(id: int, pos: Vector2) -> bool:
	var g: Dictionary = _gestures[id]
	_gestures.erase(id)
	var consumed := true
	match int(g["state"]):
		State.PENDING:
			if not bool(g["caught_fling"]) and _control_alive(g):
				_deliver_press(g)
				_deliver_release(g, g["start"])
		State.SCROLL:
			_add_sample(g, pos)
			_start_fling_from(g)
		State.HOLD, State.PASS:
			consumed = false # the GUI owns this pointer now: let the native release through
	if _gestures.is_empty():
		gesture_ended.emit()
	_update_processing()
	return consumed

func _decide(g: Dictionary, total: Vector2) -> void:
	var vertical := absf(total.y) >= absf(total.x)
	var c: Control = g["control"]
	if is_instance_valid(c) and ((not vertical and c is HSlider) or (vertical and c is VSlider)):
		g["state"] = State.PASS
		_deliver_press(g)
		return
	var sc := _scroll_for_axis(g["scrolls"], vertical)
	if sc == null:
		g["state"] = State.CANCELLED
		return
	_start_scroll(g, sc, vertical)

func _start_scroll(g: Dictionary, sc: ScrollContainer, vertical: bool) -> void:
	g["state"] = State.SCROLL
	g["target"] = sc
	g["vertical"] = vertical
	g["rem"] = 0.0
	if bool(g["emu"]):
		_emu_swallow = _emu_down # swallow the rest of the emulated mouse stream of this finger
	scroll_started.emit(sc)

func _scroll_for_axis(scrolls: Array, vertical: bool) -> ScrollContainer:
	var fallback: ScrollContainer = null
	for s in scrolls:
		var sc := s as ScrollContainer
		if not is_instance_valid(sc) or not sc.is_visible_in_tree():
			continue
		var mode := sc.vertical_scroll_mode if vertical else sc.horizontal_scroll_mode
		if mode == ScrollContainer.SCROLL_MODE_DISABLED:
			continue
		var bar: ScrollBar = sc.get_v_scroll_bar() if vertical else sc.get_h_scroll_bar()
		if bar.max_value - bar.page > 0.5:
			return sc
		if fallback == null:
			fallback = sc
	return fallback

func _apply_scroll(g: Dictionary, delta: Vector2) -> void:
	var sc: ScrollContainer = g["target"]
	if not is_instance_valid(sc) or not sc.is_visible_in_tree():
		g["state"] = State.CANCELLED
		return
	var rem := float(g["rem"]) - (delta.y if bool(g["vertical"]) else delta.x)
	var step := int(rem)
	g["rem"] = rem - float(step)
	if step == 0:
		return
	if bool(g["vertical"]):
		sc.scroll_vertical += step
	else:
		sc.scroll_horizontal += step

func _add_sample(g: Dictionary, pos: Vector2) -> void:
	var now := Time.get_ticks_usec()
	var s: Array = g["samples"]
	s.append([now, pos])
	while s.size() > 2 and now - int(s[0][0]) > VELOCITY_WINDOW_US:
		s.remove_at(0)

func _start_fling_from(g: Dictionary) -> void:
	var s: Array = g["samples"]
	if s.size() < 2:
		return
	var now := Time.get_ticks_usec()
	var first: Array = s[0]
	var last: Array = s[s.size() - 1]
	var span := float(int(last[0]) - int(first[0])) / 1000000.0
	if span < 0.012 or now - int(last[0]) > 70000:
		return # no real motion history (synthetic events) or the finger stopped before lifting
	var v2: Vector2 = ((last[1] as Vector2) - (first[1] as Vector2)) / span
	var v := -(v2.y if bool(g["vertical"]) else v2.x)
	fling(g["target"], v, bool(g["vertical"]))

## Starts an inertial scroll (px/s, positive = content moves towards the end).
func fling(sc: ScrollContainer, velocity: float, vertical: bool = true) -> void:
	if not is_instance_valid(sc) or absf(velocity) < FLING_MIN_SPEED:
		return
	velocity = clampf(velocity, -FLING_MAX_SPEED, FLING_MAX_SPEED)
	for f in _flings:
		if f["sc"] == sc:
			_flings.erase(f)
			break
	var pos := float(sc.scroll_vertical if vertical else sc.scroll_horizontal)
	_flings.append({"sc": sc, "vertical": vertical, "v": velocity, "pos": pos})
	set_process(true)

func step_flings(dt: float) -> void:
	for i in range(_flings.size() - 1, -1, -1):
		var f: Dictionary = _flings[i]
		var sc: ScrollContainer = f["sc"]
		if not is_instance_valid(sc) or not sc.is_visible_in_tree():
			_flings.remove_at(i)
			continue
		var v := float(f["v"])
		var pos := float(f["pos"]) + v * dt
		v *= exp(-FLING_FRICTION * dt)
		f["v"] = v
		f["pos"] = pos
		var want := int(round(pos))
		var vert := bool(f["vertical"])
		if vert:
			sc.scroll_vertical = want
		else:
			sc.scroll_horizontal = want
		var got := sc.scroll_vertical if vert else sc.scroll_horizontal
		if got != want or absf(v) < FLING_STOP_SPEED:
			_flings.remove_at(i) # hit an edge or ran out of speed

func is_flinging() -> bool:
	return not _flings.is_empty()

func _process(delta: float) -> void:
	var now := Time.get_ticks_msec()
	for id in _gestures.keys():
		var g: Dictionary = _gestures[id]
		if int(g["state"]) == State.PENDING and bool(g["hold"]) and now - int(g["t0"]) >= HOLD_DELAY_MS:
			if _control_alive(g):
				g["state"] = State.HOLD
				_deliver_press(g)
			else:
				g["state"] = State.CANCELLED
	if not _flings.is_empty():
		step_flings(minf(delta, 0.05))
	_update_processing()

func _update_processing() -> void:
	var need := not _flings.is_empty()
	if not need:
		for g in _gestures.values():
			if int(g["state"]) == State.PENDING and bool(g["hold"]):
				need = true
				break
	set_process(need)

# ---------------------------------------------------------------------------------------------------------
# Replay of held-back events to the GUI
# ---------------------------------------------------------------------------------------------------------
func _control_alive(g: Dictionary) -> bool:
	var c: Control = g["control"]
	return is_instance_valid(c) and c.is_visible_in_tree()

func _push(ev: InputEvent) -> void:
	var vp := get_viewport()
	if vp == null:
		return
	_replaying = true
	vp.push_input(ev, true)
	_replaying = false

func _mouse_button(pos: Vector2, pressed: bool, device: int) -> InputEventMouseButton:
	var m := InputEventMouseButton.new()
	m.device = device
	m.button_index = MOUSE_BUTTON_LEFT
	m.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	m.position = pos
	m.global_position = pos
	m.pressed = pressed
	return m

func _mouse_motion(pos: Vector2, device: int, held: bool) -> InputEventMouseMotion:
	var m := InputEventMouseMotion.new()
	m.device = device
	m.button_mask = MOUSE_BUTTON_MASK_LEFT if held else 0
	m.position = pos
	m.global_position = pos
	return m

func _deliver_press(g: Dictionary) -> void:
	var pos: Vector2 = g["start"]
	if bool(g["touch"]):
		var t := InputEventScreenTouch.new()
		t.index = int(g["id"])
		t.position = pos
		t.pressed = true
		_push(t)
		if bool(g["emu"]):
			_push(_mouse_motion(pos, InputEvent.DEVICE_ID_EMULATION, false))
			_push(_mouse_button(pos, true, InputEvent.DEVICE_ID_EMULATION))
			_emu_swallow = false # from now on the GUI owns this finger's emulated mouse stream
	else:
		var dev := int(g["device"])
		_push(_mouse_motion(pos, dev, false))
		_push(_mouse_button(pos, true, dev))

func _deliver_release(g: Dictionary, pos: Vector2) -> void:
	if bool(g["touch"]):
		if bool(g["emu"]):
			_push(_mouse_button(pos, false, InputEvent.DEVICE_ID_EMULATION))
			_emu_swallow = _emu_down # the native emulated release may still follow: swallow it
		var t := InputEventScreenTouch.new()
		t.index = int(g["id"])
		t.position = pos
		t.pressed = false
		_push(t)
	else:
		_push(_mouse_button(pos, false, int(g["device"])))

## Releases a press already delivered to the GUI without letting it count as a click (pointer is moved off the
## control first), e.g. a held mechanism button whose gesture turned into a scroll.
func _cancel_delivered_press(g: Dictionary, pos: Vector2) -> void:
	var away := Vector2(-100000.0, -100000.0)
	if bool(g["touch"]):
		if bool(g["emu"]):
			_push(_mouse_motion(away, InputEvent.DEVICE_ID_EMULATION, true))
			_push(_mouse_button(away, false, InputEvent.DEVICE_ID_EMULATION))
			_emu_swallow = _emu_down
		var t := InputEventScreenTouch.new()
		t.index = int(g["id"])
		t.position = pos
		t.pressed = false
		_push(t)
	else:
		var dev := int(g["device"])
		_push(_mouse_motion(away, dev, true))
		_push(_mouse_button(away, false, dev))

# ---------------------------------------------------------------------------------------------------------
# Hit testing (mirrors Viewport::_gui_find_control: canvas layer order, reverse child order, clip_contents)
# ---------------------------------------------------------------------------------------------------------
static func _is_hold_control(c: Control) -> bool:
	var n: Node = c
	for _i in range(3):
		if n == null or not (n is Control):
			return false
		if n.has_meta("touch_hold"):
			return bool(n.get_meta("touch_hold"))
		n = n.get_parent()
	return false

static func _is_exempt(n: Node) -> bool:
	if n is ScrollBar or n is TextEdit or n is ItemList or n is Tree or n is GraphEdit or n is ColorPicker:
		return true
	return n.has_meta("touch_scroll_exempt")

static func _has_point(c: Control, pos: Vector2) -> bool:
	var local: Vector2 = c.get_global_transform_with_canvas().affine_inverse() * pos
	return Rect2(Vector2.ZERO, c.size).has_point(local)

## Innermost managed ScrollContainer under the point (null when the point is not over a scrollable list).
func scroll_container_at(pos: Vector2) -> ScrollContainer:
	var hit := _hit_test(pos)
	if hit.is_empty():
		return null
	return (hit["scrolls"] as Array)[0] as ScrollContainer

func _hit_test(pos: Vector2) -> Dictionary:
	var any := false
	for n in get_tree().get_nodes_in_group(GROUP):
		var sc := n as ScrollContainer
		if sc != null and sc.is_visible_in_tree() and _has_point(sc, pos):
			any = true
			break
	if not any:
		return {}
	var c := find_control_at(pos)
	if c == null:
		return {}
	var scrolls: Array = []
	var n2: Node = c
	while n2 != null and n2 is Control:
		if n2 is ScrollContainer:
			if n2.has_meta("touch_scroll_off"):
				return {}
			scrolls.append(n2)
		elif scrolls.is_empty() and _is_exempt(n2):
			return {}
		if (n2 as Control).top_level:
			break
		n2 = n2.get_parent()
	if scrolls.is_empty():
		return {}
	return {"control": c, "scrolls": scrolls}

func find_control_at(pos: Vector2) -> Control:
	var roots := _gather_roots()
	for i in range(roots.size() - 1, -1, -1):
		var r := _find_at(roots[i] as Control, pos)
		if r != null:
			return r
	return null

func _gather_roots() -> Array:
	var root := get_tree().root
	var layers: Array = []
	var direct: Array = []
	for ch in root.get_children():
		if ch is Control:
			direct.append(ch)
	for l in root.find_children("*", "CanvasLayer", true, false):
		var cl := l as CanvasLayer
		if cl.visible and cl.get_viewport() == root:
			layers.append(cl)
	layers.sort_custom(func(a: CanvasLayer, b: CanvasLayer) -> bool:
		if a.layer != b.layer:
			return a.layer < b.layer
		return b.is_greater_than(a))
	var out: Array = direct
	for cl in layers:
		for ch in (cl as Node).get_children():
			if ch is Control:
				out.append(ch)
			elif not (ch is CanvasItem) or ch is Node2D:
				for gch in ch.get_children():
					if gch is Control:
						out.append(gch)
	return out

func _find_at(c: Control, pos: Vector2) -> Control:
	if not c.visible:
		return null
	if c.clip_contents and not _has_point(c, pos):
		return null
	for i in range(c.get_child_count() - 1, -1, -1):
		var ch := c.get_child(i)
		if ch is Control and not (ch as Control).top_level:
			var r := _find_at(ch as Control, pos)
			if r != null:
				return r
	if c.mouse_filter == Control.MOUSE_FILTER_IGNORE:
		return null
	if _has_point(c, pos):
		return c
	return null

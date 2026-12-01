extends RefCounted

var stick := Vector2.ZERO
var scroll_axis := 0.0
var repeat_dir := Vector2.ZERO
var repeat_after := 0.0

func clear() -> void:
	stick = Vector2.ZERO
	scroll_axis = 0.0
	repeat_dir = Vector2.ZERO

func focus_first(scope: Control) -> Control:
	var owner := scope.get_viewport().gui_get_focus_owner()
	if is_instance_valid(owner) and scope.is_ancestor_of(owner) and owner.is_visible_in_tree() and not owner.is_queued_for_deletion():
		return owner
	for node in scope.find_children("*", "Control", true, false):
		var c := node as Control
		if c.focus_mode == Control.FOCUS_ALL and c.is_visible_in_tree() and not c.is_queued_for_deletion() and not c is ScrollBar and not (c is BaseButton and c.disabled):
			c.grab_focus()
			return c
	return null

func move(scope: Control, dir: Vector2) -> void:
	var current := focus_first(scope)
	if current == null:
		return
	if current is HSlider and dir.x != 0:
		current.value += dir.x * current.step
		return
	var side := SIDE_RIGHT if dir.x > 0 else SIDE_LEFT
	if dir.y != 0:
		side = SIDE_BOTTOM if dir.y > 0 else SIDE_TOP
	var next := current.find_valid_focus_neighbor(side)
	if next != null and scope.is_ancestor_of(next):
		next.grab_focus()
		var parent := next.get_parent()
		while parent and parent != scope.get_parent():
			if parent is ScrollContainer:
				parent.ensure_control_visible(next)
			parent = parent.get_parent()

func motion(scope: Control, event: InputEventJoypadMotion) -> void:
	match event.axis:
		JOY_AXIS_LEFT_X: stick.x = event.axis_value
		JOY_AXIS_LEFT_Y: stick.y = event.axis_value
		JOY_AXIS_RIGHT_Y: scroll_axis = event.axis_value
		_: return
	var direction := Vector2.ZERO
	if stick.length() >= 0.55:
		direction = Vector2(signf(stick.x), 0) if absf(stick.x) > absf(stick.y) else Vector2(0, signf(stick.y))
	if direction != repeat_dir:
		repeat_dir = direction
		repeat_after = 0.36
		if direction != Vector2.ZERO:
			move(scope, direction)

func tick(scope: Control, dt: float) -> void:
	if repeat_dir != Vector2.ZERO:
		repeat_after -= dt
		if repeat_after <= 0:
			move(scope, repeat_dir)
			repeat_after = 0.15
	if absf(scroll_axis) > 0.18:
		for container in scope.find_children("*", "ScrollContainer", true, false):
			if container.is_visible_in_tree() and container.get_v_scroll_bar().max_value > container.size.y:
				container.scroll_vertical += roundi(scroll_axis * 720.0 * dt)
				break

func accept(scope: Control, pressed: bool) -> void:
	if focus_first(scope) == null:
		return
	var action := InputEventAction.new()
	action.action = &"ui_accept"
	action.pressed = pressed
	scope.get_viewport().push_input(action, true)

extends RefCounted
## Drift mode of a vehicle: the native side turns it into a drift build worked out from its own weight, engine and
## steering. Kept in slot.custom.drift (so garage builds and world saves carry it) and remembered per vehicle.

const PATH := "user://drift_cars.cfg"

var main: Node
var _store := ConfigFile.new()


func _init(m: Node) -> void:
	main = m
	_store.load(PATH)


func _slot(actor: int) -> Dictionary:
	return main.vehicle_slots[actor] if actor >= 0 and actor < main.vehicle_slots.size() else {}


func available() -> bool:
	return main.sim_node.can_drift_for(main.sim_node.get_active_vehicle_index())


func is_on() -> bool:
	return main.sim_node.get_drift_mode_for(main.sim_node.get_active_vehicle_index())


func apply(actor: int) -> void:
	main.sim_node.set_drift_mode_for(actor, bool(_slot(actor).get("custom", {}).get("drift", false)))


## The player's own vehicle gets back the mode it was last driven in ("drift_mode" of its config before that).
func restore(actor: int) -> void:
	var slot := _slot(actor)
	if slot.is_empty() or slot.custom.has("drift"):
		return
	slot.custom["drift"] = bool(_store.get_value("drift", _key(slot), slot.get("entry", {}).get("drift_mode", false)))
	apply(actor)


func toggle() -> void:
	if not available():
		main._show_hud_toast(Loc.t("This vehicle can't drift", "Этот транспорт дрифтить не умеет"), 1.8)
		return
	var actor: int = main.sim_node.get_active_vehicle_index()
	var slot := _slot(actor)
	slot.custom["drift"] = not is_on()
	apply(actor)
	_store.set_value("drift", _key(slot), slot.custom["drift"])
	_store.save(PATH)
	main._show_hud_toast(Loc.t("Drift mode on: turn in on a lift or the brake, hold the slide on the gas, catch it with the steering",
			"Дрифт-режим: руль на сбросе или тормозе — срыв, держи газом, лови обратным рулём") if slot.custom["drift"]
		else Loc.t("Drift mode off: stock car", "Дрифт-режим выключен: машина стоковая"), 2.8)


func _key(slot: Dictionary) -> String:
	return str(slot.get("entry", {}).get("path", "?"))

class_name StorageCache
extends Interactable
## A storage cache built by the agent. Surplus materials can be stored
## ("store"), and materials an active project needs can be taken back out
## ("gather"), which saves trips to distant trees and rocks.

var storage: Dictionary = {}


func _init() -> void:
	kind = "storage"
	label = "storage cache"
	resource_type = "storage"
	capacity = 0.0
	sprite_key = "storage"
	actions = ["store", "gather", "inspect"]


func available() -> bool:
	return true


static func withdrawable(store: Dictionary, wanted: Dictionary) -> Dictionary:
	var out := {}
	for k in wanted:
		var n := mini(int(wanted[k]), int(store.get(k, 0)))
		if n > 0:
			out[k] = n
	return out


func can_perform(action: String, agent: Node) -> bool:
	if not supports(action):
		return false
	match action:
		"store": return agent != null and agent.has_method("storable") and not agent.storable().is_empty()
		"gather": return agent != null and agent.has_method("project_needs") and not withdrawable(storage, agent.project_needs()).is_empty()
	return true


func perform(action: String, agent: Node) -> Dictionary:
	if not can_perform(action, agent):
		return {"success": false, "note": "The storage cache had nothing to offer for %s" % action}
	times_used += 1
	match action:
		"inspect":
			return {"success": true, "note": "Checked the storage cache (%s)" % (Blueprints.cost_text(storage) if not storage.is_empty() else "empty"), "effect": 1.0}
		"store":
			var given: Dictionary = agent.take_storable()
			for k in given:
				storage[k] = int(storage.get(k, 0)) + int(given[k])
			state_changed.emit(self)
			return {"success": true, "note": "Stored %s in the cache" % Blueprints.cost_text(given), "effect": 1.0}
	var take := withdrawable(storage, agent.project_needs())
	var got := {}
	for k in take:
		var n := mini(int(take[k]), agent.carry_cap(k) - int(agent.inventory.get(k, 0)))
		if n > 0:
			storage[k] = int(storage[k]) - n
			if storage[k] <= 0:
				storage.erase(k)
			got[k] = n
	state_changed.emit(self)
	return {"success": true, "note": "Took %s from the cache" % Blueprints.cost_text(got), "yield": got, "effect": 1.0}


func describe() -> Dictionary:
	var d := super.describe()
	d["stored"] = storage.duplicate()
	return d


func to_save() -> Dictionary:
	return {"times_used": times_used, "storage": storage.duplicate()}


func apply_save(d: Dictionary) -> void:
	times_used = int(d.get("times_used", 0))
	var s: Variant = d.get("storage", {})
	storage = s.duplicate() if s is Dictionary else {}

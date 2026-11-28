class_name Shelter
extends Interactable
## A small shelter (or a house the agent built). Resting inside restores much
## more energy than resting outdoors. Carried wood and stone that no project
## needs are deposited into its storage, and an active project can draw them
## back out with "gather".

const REST_MULTIPLIER := 1.95

var storage: Dictionary = {}


func _init() -> void:
	kind = "shelter"
	label = "shelter"
	resource_type = "shelter"
	capacity = 0.0
	footprint = Vector2i(2, 2)
	sprite_key = "shelter"
	actions = ["rest", "gather", "inspect"]


## variant "house": a home the agent built itself.
func configure(d: Dictionary) -> void:
	if str(d.get("variant", "")) == "house":
		label = "house"
		sprite_key = "house"


func available() -> bool:
	return true


func stored() -> Dictionary:
	return storage


## The door is on the south side only.
func interaction_cells(nav: NavGrid) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var cells := nav.cells_in_rect(blocked_rect())
	if cells.is_empty():
		return out
	var a: Vector2i = cells[0]
	var b: Vector2i = cells[cells.size() - 1]
	for x in range(a.x, b.x + 1):
		var c := Vector2i(x, b.y + 1)
		if nav.walkable(c):
			out.append(c)
	return out


func can_perform(action: String, agent: Node) -> bool:
	if action == "gather":
		return agent != null and agent.has_method("project_needs") and not StorageCache.withdrawable(storage, agent.project_needs()).is_empty()
	return super.can_perform(action, agent)


func perform(action: String, agent: Node) -> Dictionary:
	if not can_perform(action, agent):
		return {"success": false, "note": "Could not %s at the %s" % [action, label]}
	times_used += 1
	if action == "inspect":
		return {"success": true, "note": "Looked around the %s" % label, "effect": 1.0}
	if action == "gather":
		var take := StorageCache.withdrawable(storage, agent.project_needs())
		var got := {}
		for k in take:
			var n := mini(int(take[k]), agent.carry_cap(k) - int(agent.inventory.get(k, 0)))
			if n > 0:
				storage[k] = int(storage[k]) - n
				if storage[k] <= 0:
					storage.erase(k)
				got[k] = n
		state_changed.emit(self)
		return {"success": true, "note": "Took %s from the %s" % [Blueprints.cost_text(got), label], "yield": got, "effect": 1.0}
	var deposited := {}
	if agent != null and agent.has_method("take_storable"):
		deposited = agent.take_storable()
		for item in deposited:
			storage[item] = int(storage.get(item, 0)) + int(deposited[item])
	var note := "Rested inside the %s" % label
	if not deposited.is_empty():
		note += " and stored " + ", ".join(deposited.keys().map(func(k): return "%s %s" % [deposited[k], k]))
	state_changed.emit(self)
	return {"success": true, "note": note, "effect": REST_MULTIPLIER}


func describe() -> Dictionary:
	var d := super.describe()
	d["storage"] = storage.duplicate()
	d["stored"] = storage.duplicate()
	return d


func to_save() -> Dictionary:
	return {"times_used": times_used, "storage": storage.duplicate()}


func apply_save(d: Dictionary) -> void:
	times_used = int(d.get("times_used", 0))
	var s: Variant = d.get("storage", {})
	storage = s.duplicate() if s is Dictionary else {}

class_name Shelter
extends Interactable
## A small shelter. Resting inside restores much more energy than resting
## outdoors. Carried wood and stone are deposited into its storage, which is
## the hook for future inventory, crafting and construction systems.

const REST_MULTIPLIER := 1.95

var storage: Dictionary = {}


func _init() -> void:
	kind = "shelter"
	label = "shelter"
	resource_type = "shelter"
	capacity = 0.0
	footprint = Vector2i(2, 2)
	sprite_key = "shelter"
	actions = ["rest", "inspect"]


func available() -> bool:
	return true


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


func perform(action: String, agent: Node) -> Dictionary:
	if not can_perform(action, agent):
		return {"success": false, "note": "Could not enter the shelter"}
	times_used += 1
	if action == "inspect":
		return {"success": true, "note": "Looked around the shelter", "effect": 1.0}
	var deposited := {}
	if agent != null and agent.has_method("take_storable"):
		deposited = agent.take_storable()
		for item in deposited:
			storage[item] = int(storage.get(item, 0)) + int(deposited[item])
	var note := "Rested inside the shelter"
	if not deposited.is_empty():
		note += " and stored " + ", ".join(deposited.keys().map(func(k): return "%s %s" % [deposited[k], k]))
	state_changed.emit(self)
	return {"success": true, "note": note, "effect": REST_MULTIPLIER}


func describe() -> Dictionary:
	var d := super.describe()
	d["storage"] = storage.duplicate()
	return d


func to_save() -> Dictionary:
	return {"times_used": times_used, "storage": storage.duplicate()}


func apply_save(d: Dictionary) -> void:
	times_used = int(d.get("times_used", 0))
	var s: Variant = d.get("storage", {})
	storage = s.duplicate() if s is Dictionary else {}

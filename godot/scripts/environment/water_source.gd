class_name WaterSource
extends Interactable
## A pond. Its footprint is painted as water by the terrain builder and is
## fully solid (deep water); the agent drinks from the walkable shore cells.

func _init() -> void:
	kind = "water"
	label = "pond"
	resource_type = "water"
	capacity = 0.0
	quantity = 0.0
	footprint = Vector2i(3, 3)
	actions = ["drink", "inspect"]


func available() -> bool:
	return true


func _on_consumed(_action: String) -> Dictionary:
	return {"success": true, "note": "Drank from a pond", "effect": 1.0}


func perform(action: String, agent: Node) -> Dictionary:
	if not can_perform(action, agent):
		return {"success": false, "note": "The pond could not be used for %s" % action}
	times_used += 1
	if action == "inspect":
		return {"success": true, "note": "Studied the pond's edge", "effect": 1.0}
	return _on_consumed(action)


func describe() -> Dictionary:
	var d := super.describe()
	d["size"] = [footprint.x, footprint.y]
	return d


func to_save() -> Dictionary:
	return {"times_used": times_used, "size": [footprint.x, footprint.y]}


func apply_save(d: Dictionary) -> void:
	times_used = int(d.get("times_used", 0))

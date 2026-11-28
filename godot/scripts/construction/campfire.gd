class_name Campfire
extends Interactable
## A campfire built by the agent. Resting beside it restores more energy
## than resting on bare grass (less than a shelter), and the agent stays
## visible while it rests.

const REST_MULTIPLIER := 1.4


func _init() -> void:
	kind = "campfire"
	label = "campfire"
	resource_type = "warmth"
	capacity = 0.0
	sprite_key = "campfire"
	actions = ["rest", "inspect"]


func _build_visual() -> void:
	super._build_visual()
	var info := SpriteLibrary.sprite("campfire_ring")
	var ring := Sprite2D.new()
	ring.name = "Ring"
	ring.texture = info.texture
	ring.centered = false
	ring.offset = -info.anchor
	ring.z_index = -1
	add_child(ring)
	move_child(ring, 0)


func available() -> bool:
	return true


func perform(action: String, agent: Node) -> Dictionary:
	if not can_perform(action, agent):
		return {"success": false, "note": "The campfire could not be used"}
	times_used += 1
	if action == "inspect":
		return {"success": true, "note": "Watched the campfire crackle", "effect": 1.0}
	return {"success": true, "note": "Rested by the campfire", "effect": REST_MULTIPLIER}


func to_save() -> Dictionary:
	return {"times_used": times_used}


func apply_save(d: Dictionary) -> void:
	times_used = int(d.get("times_used", 0))

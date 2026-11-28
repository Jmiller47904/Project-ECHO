class_name BerryBush
extends Interactable
## A berry bush: the primary food source. Berries can be eaten on the spot
## or gathered into the agent's inventory. Visible berries track the stock,
## the bush dulls when empty, and berries regrow over time.

const BERRY_SPOTS := [Vector2(-14, -30), Vector2(10, -38), Vector2(16, -22), Vector2(-4, -44), Vector2(-20, -16)]

var _berries: Array[Sprite2D] = []


func _init() -> void:
	kind = "berry_bush"
	label = "berry bush"
	resource_type = "food"
	capacity = 3.0
	quantity = 3.0
	regen_per_minute = 2.0   # v0.1 rate: one berry per 30 s
	lifetime = 8.0           # a wild bush gives 8 berries in all, then withers
	sprite_key = "bush"
	actions = ["eat", "gather", "inspect"]


func _on_consumed(action: String) -> Dictionary:
	if action == "gather":
		return {"success": true, "note": "Gathered berries to carry", "yield": {"berries": 1}, "effect": 1.0}
	return {"success": true, "note": "Ate berries from a berry bush", "effect": 1.0}


func refresh_visual() -> void:
	if _sprite == null:
		return
	if _berries.is_empty():
		var info := SpriteLibrary.sprite("berry")
		var count := int(ceil(capacity))
		for i in count:
			var b := Sprite2D.new()
			b.texture = info.texture
			b.region_enabled = info.region.has_area()
			if b.region_enabled:
				b.region_rect = info.region
			b.position = BERRY_SPOTS[i % BERRY_SPOTS.size()] * SpriteLibrary.manifest().get("berry_spread", 1.0)
			add_child(b)
			_berries.append(b)
	for i in _berries.size():
		_berries[i].visible = i < int(quantity)
	if exhausted():
		_sprite.modulate = Color(0.62, 0.52, 0.4)    # withered for good
	elif neglected():
		_sprite.modulate = Color(0.85, 0.82, 0.62)
	else:
		_sprite.modulate = Color(0.72, 0.78, 0.68) if is_depleted() else Color.WHITE

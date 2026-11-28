class_name RockResource
extends Interactable
## A rock: an obstacle and landmark that can optionally yield stone.

func _init() -> void:
	kind = "rock"
	label = "rock"
	resource_type = "stone"
	capacity = 3.0
	quantity = 3.0
	regen_per_minute = 0.2
	lifetime = 6.0           # stone never comes back once a rock is broken up
	sprite_key = "rock"
	actions = ["gather", "inspect"]


func _on_consumed(_action: String) -> Dictionary:
	return {"success": true, "note": "Chipped stone from a rock", "yield": {"stone": 1}, "effect": 1.0}


func refresh_visual() -> void:
	if _sprite != null:
		_sprite.modulate = Color(0.62, 0.62, 0.66) if exhausted() else (Color(0.85, 0.85, 0.88) if is_depleted() else Color.WHITE)
		_sprite.scale = Vector2.ONE * (0.75 if exhausted() else 1.0)

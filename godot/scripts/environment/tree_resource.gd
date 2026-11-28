class_name TreeResource
extends Interactable
## A tree: a physical obstacle that yields wood and slowly regrows.
## When fully harvested it is shown as a stump but still blocks movement.

var _stump: Sprite2D


func _init() -> void:
	kind = "tree"
	label = "tree"
	resource_type = "wood"
	capacity = 4.0
	quantity = 4.0
	regen_per_minute = 0.6
	sprite_key = "tree"
	actions = ["gather", "inspect"]


func _on_consumed(_action: String) -> Dictionary:
	return {"success": true, "note": "Gathered wood from a tree", "yield": {"wood": 1}, "effect": 1.0}


func refresh_visual() -> void:
	if _sprite == null:
		return
	var depleted := is_depleted()
	_sprite.visible = not depleted
	if depleted and _stump == null:
		_stump = Sprite2D.new()
		var info := SpriteLibrary.sprite("tree_stump")
		_stump.texture = info.texture
		_stump.centered = false
		_stump.region_enabled = info.region.has_area()
		if _stump.region_enabled:
			_stump.region_rect = info.region
		_stump.offset = -info.anchor
		add_child(_stump)
	if _stump != null:
		_stump.visible = depleted

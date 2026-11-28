class_name TreeResource
extends Interactable
## A tree: a physical obstacle that yields wood (and, every second cut, a
## seed). A wild tree regrows wood slowly but is spent for good after
## `lifetime` cuts and stays a stump. A tree the agent planted from a seed
## starts as a sapling, grows to full size over GROW_TIME, and never runs
## out as long as it is tended.

const GROW_TIME := 300.0   ## half a day from sapling to a tree that can be cut

var growth := 1.0
var _stump: Sprite2D


func _init() -> void:
	kind = "tree"
	label = "tree"
	resource_type = "wood"
	capacity = 4.0
	quantity = 4.0
	regen_per_minute = 0.6
	lifetime = 6.0
	sprite_key = "tree"
	actions = ["gather", "inspect"]


func configure(d: Dictionary) -> void:
	super.configure(d)
	if d.get("planted", false):
		cultivated = true
		growth = 0.0
		quantity = 0.0
		label = "young tree"


func growing() -> bool:
	return growth < 1.0


func available() -> bool:
	return not growing() and super.available()


func simulate(dt: float) -> void:
	if growing():
		if cultivated:
			since_tended += dt
		var was := growth
		growth = minf(1.0, growth + dt / GROW_TIME * (NEGLECT_REGEN if neglected() else 1.0))
		if growth >= 1.0:
			label = "tree"
			quantity = 1.0
			state_changed.emit(self)
		if int(was * 10) != int(growth * 10):
			refresh_visual()
		return
	super.simulate(dt)


func _on_consumed(_action: String) -> Dictionary:
	var y := {"wood": 1}
	if int(harvested) % 2 == 0:
		y["seeds"] = 1
	return {"success": true, "note": "Gathered wood from a tree" + (" and kept a seed" if y.has("seeds") else ""), "yield": y, "effect": 1.0}


func describe() -> Dictionary:
	var d := super.describe()
	if growing():
		d["growing"] = snappedf(growth, 0.01)
		d["available"] = false
	return d


func refresh_visual() -> void:
	if _sprite == null:
		return
	if growing():
		_sprite.visible = true
		_sprite.scale = Vector2.ONE * (0.35 + 0.65 * growth)
		if _stump != null:
			_stump.visible = false
		return
	_sprite.scale = Vector2.ONE
	var depleted := is_depleted()
	_sprite.visible = not depleted
	_sprite.modulate = Color(0.85, 0.88, 0.7) if neglected() else Color.WHITE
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
		_stump.modulate = Color(0.75, 0.7, 0.65) if exhausted() else Color.WHITE


func to_save() -> Dictionary:
	var d := super.to_save()
	d["growth"] = growth
	return d


func apply_save(d: Dictionary) -> void:
	growth = clampf(float(d.get("growth", growth)), 0.0, 1.0)
	if growing():
		label = "young tree"
	super.apply_save(d)

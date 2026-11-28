class_name WaterSource
extends Interactable
## A pond. Its footprint is painted as water by the terrain builder and is
## fully solid (deep water); the agent drinks from the walkable shore cells.
## The agent may span it with a bridge: bridged tiles become walkable and
## their collision is removed, while the rest of the pond stays deep water.

var bridged: Array[Vector2i] = []
var _bridge_sprites: Array[Sprite2D] = []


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


## One collision rectangle per horizontal run of unbridged tiles, inset so the
## physical body stays inside the navigation block.
func _build_collision() -> void:
	for c in get_children():
		if c is CollisionShape2D:
			remove_child(c)
			c.queue_free()
	for y in range(tile_origin.y, tile_origin.y + footprint.y):
		var x := tile_origin.x
		while x < tile_origin.x + footprint.x:
			if bridged.has(Vector2i(x, y)):
				x += 1
				continue
			var start := x
			while x < tile_origin.x + footprint.x and not bridged.has(Vector2i(x, y)):
				x += 1
			var cs := CollisionShape2D.new()
			cs.name = "Collision" if start == tile_origin.x and y == tile_origin.y else "Collision%d_%d" % [start, y]
			var rect := RectangleShape2D.new()
			rect.size = Vector2((x - start) * TILE, TILE) - Vector2(8, 8)
			cs.shape = rect
			cs.position = Vector2(start * TILE + (x - start) * TILE / 2.0, y * TILE + TILE / 2.0) - position
			add_child(cs)


## Tiles of this pond in a straight row or column, given in world tiles.
func can_bridge(tiles: Array) -> bool:
	if tiles.is_empty():
		return false
	var r := tile_rect()
	for t in tiles:
		if not r.has_point(t) or bridged.has(t):
			return false
	return true


func add_bridge(tiles: Array, nav: NavGrid) -> void:
	var horizontal: bool = tiles.size() < 2 or tiles[0].y == tiles[1].y
	for t in tiles:
		var tile: Vector2i = t
		bridged.append(tile)
		nav.unblock(nav.cells_in_rect(Rect2(Vector2(tile * TILE), Vector2(TILE, TILE))))
		var info := SpriteLibrary.sprite("bridge_h" if horizontal else "bridge_v")
		var s := Sprite2D.new()
		s.texture = info.texture
		s.centered = true
		s.z_index = -12
		s.position = Vector2(tile * TILE) + Vector2(TILE / 2.0, TILE / 2.0) - position
		add_child(s)
		_bridge_sprites.append(s)
	_build_collision()


func describe() -> Dictionary:
	var d := super.describe()
	d["size"] = [footprint.x, footprint.y]
	if not bridged.is_empty():
		d["bridged"] = bridged.size()
	return d


func to_save() -> Dictionary:
	return {"times_used": times_used, "size": [footprint.x, footprint.y]}


func apply_save(d: Dictionary) -> void:
	times_used = int(d.get("times_used", 0))

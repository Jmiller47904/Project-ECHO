class_name WaterSource
extends Interactable
## A pond. Its footprint is painted as water by the terrain builder and is
## fully solid (deep water); the agent drinks from the walkable shore cells.
## The agent may span it with a bridge: bridged tiles become walkable and
## their collision is removed, while the rest of the pond stays deep water.
##
## Water is finite: a pond holds LEVEL_PER_TILE drinks per tile of surface.
## Each drink (and each canteen fill) lowers the level; ground seepage and,
## much faster, rain raise it again. A pond that is drunk faster than it
## refills runs dry until the weather or time restores it. It never
## disappears, so dry ponds are a temporary scarcity, not a permanent loss.

const LEVEL_PER_TILE := 6.0
const SEEP_PER_TILE := 0.06   ## drinks per minute per tile from groundwater
const RAIN_PER_TILE := 0.5    ## drinks per minute per tile while it rains

var bridged: Array[Vector2i] = []
var _bridge_sprites: Array[Sprite2D] = []
var _sized := false


func _init() -> void:
	kind = "water"
	label = "pond"
	resource_type = "water"
	capacity = 0.0
	quantity = 0.0
	footprint = Vector2i(3, 3)
	actions = ["drink", "fill", "inspect"]


## Capacity depends on the footprint, which the world sets after _init.
func _ready() -> void:
	_size_level()
	super._ready()


func _size_level() -> void:
	if _sized:
		return
	_sized = true
	var area := float(footprint.x * footprint.y)
	capacity = area * LEVEL_PER_TILE
	quantity = capacity
	regen_per_minute = area * SEEP_PER_TILE


func available() -> bool:
	return quantity >= 1.0


func simulate(dt: float) -> void:
	if World.raining and quantity < capacity:
		var was := available()
		quantity = minf(capacity, quantity + dt * float(footprint.x * footprint.y) * RAIN_PER_TILE / 60.0)
		if was != available():
			state_changed.emit(self)
	super.simulate(dt)


func can_perform(action: String, agent: Node) -> bool:
	if action == "fill":
		return available() and agent != null and agent.has_method("carry_cap") and int(agent.inventory.get("water", 0)) < agent.carry_cap("water")
	return super.can_perform(action, agent)


func perform(action: String, agent: Node) -> Dictionary:
	if not can_perform(action, agent):
		return {"success": false, "note": "The pond could not be used for %s%s" % [action, " (it has run dry)" if not available() else ""], "code": "depleted" if not available() else "precondition"}
	times_used += 1
	if action == "inspect":
		return {"success": true, "note": "Studied the pond's edge (%s)" % level_text(), "effect": 1.0}
	if action == "fill":
		var room: int = agent.carry_cap("water") - int(agent.inventory.get("water", 0))
		var n := mini(room, int(floor(quantity)))
		quantity -= n
		state_changed.emit(self)
		return {"success": true, "note": "Filled the canteen at a pond (%d drinks)" % n, "yield": {"water": n}, "effect": 1.0}
	quantity = maxf(0.0, quantity - 1.0)
	state_changed.emit(self)
	var note := "Drank from a pond"
	if quantity < capacity * 0.25:
		note += "; the water is getting low"
	return {"success": true, "note": note, "effect": 1.0}


func level_text() -> String:
	return "dry" if not available() else ("%d%% full" % roundi(quantity / maxf(1.0, capacity) * 100.0))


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
	return {"times_used": times_used, "size": [footprint.x, footprint.y], "quantity": quantity}


## Saves from before water was finite carry no level: those ponds are full.
func apply_save(d: Dictionary) -> void:
	_size_level()
	times_used = int(d.get("times_used", 0))
	quantity = clampf(float(d.get("quantity", capacity)), 0.0, capacity)

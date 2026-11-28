class_name TerrainBuilder
extends Node2D
## Builds the visual terrain from a WorldLayout using TileMapLayer nodes:
##   Water  (z -30)  open water / pond beds
##   Foam   (z -25)  animated shoreline foam (only when the pack provides it)
##   Ground (z -20)  grass, edge pieces chosen by a 4-neighbour autotiler
##   Path   (z -15)  dirt paths, autotiled the same way over the grass
##   Decals (z -10)  flowers and tufts (non-blocking, not Y-sorted)
## It also owns the coast collision body so the agent can never walk into
## open water.

const TILE := 64

var layout: WorldLayout
var water: TileMapLayer
var ground: TileMapLayer
var path_layer: TileMapLayer
var foam_root: Node2D
var decals: Node2D
var coast_body: StaticBody2D

var _ground_src := -1
var _path_src := -1
var _water_src := -1
var _ground_atlas: Dictionary
var _path_atlas: Dictionary
var _foam: Dictionary = {}  # Vector2i -> AnimatedSprite2D


func build(p_layout: WorldLayout) -> void:
	layout = p_layout
	water = _make_layer("Water", -30)
	foam_root = Node2D.new()
	foam_root.name = "Foam"
	foam_root.z_index = -25
	add_child(foam_root)
	ground = _make_layer("Ground", -20)
	path_layer = _make_layer("Path", -15)
	decals = Node2D.new()
	decals.name = "Decals"
	decals.z_index = -10
	add_child(decals)

	_ground_atlas = SpriteLibrary.tile_atlas("ground")
	_path_atlas = SpriteLibrary.tile_atlas("path")
	var water_atlas := SpriteLibrary.tile_atlas("water")
	var ts := TileSet.new()
	ts.tile_size = Vector2i(TILE, TILE)
	_ground_src = ts.add_source(_atlas_source(_ground_atlas))
	_path_src = ts.add_source(_atlas_source(_path_atlas))
	_water_src = ts.add_source(_atlas_source(water_atlas))
	for l in [water, ground, path_layer]:
		l.tile_set = ts

	for y in layout.size.y:
		for x in layout.size.x:
			water.set_cell(Vector2i(x, y), _water_src, water_atlas.origin)
	refresh_rect(Rect2i(Vector2i.ZERO, layout.size))
	for d in layout.decor:
		var info := SpriteLibrary.sprite(d.key)
		var s := Sprite2D.new()
		s.texture = info.texture
		s.centered = false
		s.region_enabled = info.region.has_area()
		if s.region_enabled:
			s.region_rect = info.region
		s.offset = -info.anchor
		s.position = d.pos
		decals.add_child(s)
	_build_coast_collision()


func _make_layer(n: String, z: int) -> TileMapLayer:
	var l := TileMapLayer.new()
	l.name = n
	l.z_index = z
	add_child(l)
	return l


func _atlas_source(atlas: Dictionary) -> TileSetAtlasSource:
	var src := TileSetAtlasSource.new()
	src.texture = atlas.texture
	src.texture_region_size = Vector2i(atlas.tile, atlas.tile)
	var o: Vector2i = atlas.origin
	var span := Vector2i(4, 4) if atlas.layout == "block4" else Vector2i(1, 1)
	for y in span.y:
		for x in span.x:
			var c := o + Vector2i(x, y)
			if src.get_tile_at_coords(c) == Vector2i(-1, -1):
				src.create_tile(c)
	return src


## Column/row selection for the 4x4 block: 0 = left/top, 1 = centre/mid,
## 2 = right/bottom, 3 = single (open on both sides).
static func block4(n: bool, s: bool, e: bool, w: bool) -> Vector2i:
	var col := 1 if (w and e) else (0 if e else (2 if w else 3))
	var row := 1 if (n and s) else (0 if s else (2 if n else 3))
	return Vector2i(col, row)


## Re-autotiles a rectangle (plus a 1-tile border) after the layout changes.
func refresh_rect(r: Rect2i) -> void:
	var g := r.grow(1)
	for y in range(g.position.y, g.end.y):
		for x in range(g.position.x, g.end.x):
			var t := Vector2i(x, y)
			if not layout.in_bounds(t):
				continue
			if layout.is_land(t):
				var c := block4(layout.is_land(t + Vector2i.UP), layout.is_land(t + Vector2i.DOWN), layout.is_land(t + Vector2i.RIGHT), layout.is_land(t + Vector2i.LEFT))
				ground.set_cell(t, _ground_src, _ground_atlas.origin + c)
			else:
				ground.erase_cell(t)
			if layout.is_path(t) and layout.is_land(t):
				var pc := block4(layout.is_path(t + Vector2i.UP), layout.is_path(t + Vector2i.DOWN), layout.is_path(t + Vector2i.RIGHT), layout.is_path(t + Vector2i.LEFT))
				path_layer.set_cell(t, _path_src, _path_atlas.origin + pc)
			else:
				path_layer.erase_cell(t)
			_update_foam(t)


func _update_foam(t: Vector2i) -> void:
	var entry: Dictionary = SpriteLibrary.manifest().get("animations", {}).get("foam", {})
	if entry.is_empty():
		return
	var shore := layout.is_land(t)
	if shore:
		shore = false
		for d in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
			if layout.in_bounds(t + d) and not layout.is_land(t + d):
				shore = true
	if shore and not _foam.has(t):
		var aset := SpriteLibrary.animation_set("foam")
		var a := AnimatedSprite2D.new()
		a.sprite_frames = aset.frames
		a.centered = true
		a.position = Vector2(t * TILE) + Vector2(TILE / 2.0, TILE / 2.0)
		var names: PackedStringArray = aset.frames.get_animation_names()
		a.play(names[0])
		a.frame = (t.x * 3 + t.y * 5) % maxi(1, aset.frames.get_frame_count(names[0]))
		foam_root.add_child(a)
		_foam[t] = a
	elif not shore and _foam.has(t):
		_foam[t].queue_free()
		_foam.erase(t)


## Ocean (water that is not part of a pond) gets merged rectangular colliders,
## one per horizontal run per row. Ponds supply their own collision.
func _build_coast_collision() -> void:
	coast_body = StaticBody2D.new()
	coast_body.name = "Coast"
	coast_body.collision_layer = 1
	coast_body.collision_mask = 0
	add_child(coast_body)
	var pond_tiles := {}
	for p in layout.ponds:
		var r: Rect2i = p.rect
		for y in range(r.position.y, r.end.y):
			for x in range(r.position.x, r.end.x):
				pond_tiles[Vector2i(x, y)] = true
	for y in layout.size.y:
		var x := 0
		while x < layout.size.x:
			var t := Vector2i(x, y)
			if not layout.is_land(t) and not pond_tiles.has(t):
				var start := x
				while x < layout.size.x and not layout.is_land(Vector2i(x, y)) and not pond_tiles.has(Vector2i(x, y)):
					x += 1
				var cs := CollisionShape2D.new()
				var rect := RectangleShape2D.new()
				rect.size = Vector2((x - start) * TILE, TILE)
				cs.shape = rect
				cs.position = Vector2(start * TILE + rect.size.x / 2.0, y * TILE + TILE / 2.0)
				coast_body.add_child(cs)
			else:
				x += 1


## Ocean tiles (not ponds), for navigation blocking.
func ocean_tiles() -> Array[Vector2i]:
	var pond_tiles := {}
	for p in layout.ponds:
		var r: Rect2i = p.rect
		for y in range(r.position.y, r.end.y):
			for x in range(r.position.x, r.end.x):
				pond_tiles[Vector2i(x, y)] = true
	var out: Array[Vector2i] = []
	for y in layout.size.y:
		for x in layout.size.x:
			var t := Vector2i(x, y)
			if not layout.is_land(t) and not pond_tiles.has(t):
				out.append(t)
	return out

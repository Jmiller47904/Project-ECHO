class_name WorldLayout
extends RefCounted
## Deterministic description of the woodland habitat.
##
## The world is pure data until the World node instantiates it, which keeps
## generation testable and makes expansion additive: append a region to
## REGIONS (or call add_region at runtime) and existing object IDs are
## unaffected, because every region draws from its own seeded RNG and IDs are
## namespaced by region ("whispering_woods/tree-07").

const TILE := 64
const SIZE := Vector2i(56, 40)

## Hand-authored regions. rect = tile rectangle. Counts are targets; organic
## placement may place slightly fewer when space runs out.
const REGIONS := [
	{"id": "spawn_clearing", "name": "Spawn Clearing", "rect": [10, 15, 14, 10], "clearing": true,
		"shelter": [14, 16], "pond": [22, 17, 2, 2], "trees": 2, "bushes": 2, "rocks": 1, "flowers": 26},
	{"id": "whispering_woods", "name": "Whispering Woods", "rect": [25, 3, 16, 13],
		"trees": 38, "bushes": 3, "rocks": 2, "flowers": 8},
	{"id": "mirror_pond", "name": "Mirror Pond", "rect": [29, 21, 13, 11], "pond": [33, 24, 5, 3],
		"trees": 5, "bushes": 3, "rocks": 2, "flowers": 18},
	{"id": "stone_ridge", "name": "Stone Ridge", "rect": [43, 4, 10, 12],
		"trees": 4, "bushes": 1, "rocks": 13, "flowers": 4},
	{"id": "berry_meadow", "name": "Berry Meadow", "rect": [5, 28, 17, 9],
		"trees": 3, "bushes": 7, "rocks": 1, "flowers": 40},
	{"id": "reed_pond", "name": "Reed Pond", "rect": [4, 4, 11, 9], "pond": [7, 7, 3, 3],
		"trees": 7, "bushes": 2, "rocks": 1, "flowers": 10},
	{"id": "far_grove", "name": "Far Grove", "rect": [43, 23, 10, 13], "pond": [47, 29, 2, 2],
		"trees": 11, "bushes": 3, "rocks": 2, "flowers": 12},
]

const FLOWER_KEYS := ["flower_red", "flower_yellow", "flower_white", "flower_blue", "grass_tuft"]

var seed_value := 2026
var size := SIZE
var land := PackedByteArray()      # 1 = ground, 0 = water
var path := PackedByteArray()      # 1 = dirt path
var occupied := PackedByteArray()  # 1 = blocker or clearance
var ponds: Array = []              # {id, rect: Rect2i, region}
var objects: Array = []            # {type, id, tile: Vector2i, region}
var decor: Array = []              # {key, pos: Vector2}
var regions: Array = []            # {id, name, rect: Rect2i}
var spawn_tile := Vector2i(17, 21)


static func generate(p_seed: int = 2026) -> WorldLayout:
	var w := WorldLayout.new()
	w.seed_value = p_seed
	w._build()
	return w


func idx(t: Vector2i) -> int:
	return t.y * size.x + t.x


func in_bounds(t: Vector2i) -> bool:
	return t.x >= 0 and t.y >= 0 and t.x < size.x and t.y < size.y


func is_land(t: Vector2i) -> bool:
	return in_bounds(t) and land[idx(t)] == 1


func is_path(t: Vector2i) -> bool:
	return in_bounds(t) and path[idx(t)] == 1


func is_free(t: Vector2i) -> bool:
	return is_land(t) and occupied[idx(t)] == 0


func region_at(t: Vector2i) -> String:
	for r in regions:
		if (r.rect as Rect2i).has_point(t):
			return r.id
	return "wilds"


func region_name(id: String) -> String:
	for r in regions:
		if r.id == id:
			return r.name
	return "the wilds"


func _rng(tag: String) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%s:%s" % [seed_value, tag])
	return rng


func _build() -> void:
	var n := size.x * size.y
	land.resize(n)
	path.resize(n)
	occupied.resize(n)
	land.fill(0)
	path.fill(0)
	occupied.fill(0)
	for r in REGIONS:
		var a: Array = r.rect
		regions.append({"id": r.id, "name": r.name, "rect": Rect2i(a[0], a[1], a[2], a[3])})
	_build_coast()
	for r in REGIONS:
		if r.has("pond"):
			var p: Array = r.pond
			add_pond("%s/pond" % r.id, Rect2i(p[0], p[1], p[2], p[3]), r.id)
	for r in REGIONS:
		if r.has("shelter"):
			var s: Array = r.shelter
			_reserve(Rect2i(s[0], s[1], 2, 2), 1)
			objects.append({"type": "shelter", "id": "%s/shelter" % r.id, "tile": Vector2i(s[0], s[1]), "region": r.id})
	_build_paths()
	# Keep the spawn point and its surroundings open.
	_reserve(Rect2i(spawn_tile - Vector2i(1, 1), Vector2i(3, 3)), 0)
	for r in REGIONS:
		_populate_region(r)
	_populate_wilds()


func _build_coast() -> void:
	var noise := FastNoiseLite.new()
	noise.seed = seed_value
	noise.frequency = 0.09
	for y in size.y:
		for x in size.x:
			var edge := mini(mini(x, y), mini(size.x - 1 - x, size.y - 1 - y))
			var margin := 2.0 + (noise.get_noise_2d(x, y) + 1.0) * 0.9
			land[idx(Vector2i(x, y))] = 1 if edge >= margin else 0
	_smooth_land()


## Removes one-tile peninsulas and notches so every land tile has a matching
## edge piece in the 4x4 terrain block (keeps transitions clean).
func _smooth_land() -> void:
	for _pass in 3:
		var changed := false
		for y in range(1, size.y - 1):
			for x in range(1, size.x - 1):
				var t := Vector2i(x, y)
				var horiz := int(is_land(t + Vector2i.LEFT)) + int(is_land(t + Vector2i.RIGHT))
				var vert := int(is_land(t + Vector2i.UP)) + int(is_land(t + Vector2i.DOWN))
				if is_land(t) and (horiz == 0 or vert == 0):
					land[idx(t)] = 0
					changed = true
				elif not is_land(t) and horiz == 2 and vert == 2:
					land[idx(t)] = 1
					changed = true
		if not changed:
			break


## Marks a pond (also used for observer-placed ponds). Returns false if invalid.
func add_pond(id: String, r: Rect2i, region_id: String) -> bool:
	for y in range(r.position.y, r.end.y):
		for x in range(r.position.x, r.end.x):
			if not is_land(Vector2i(x, y)):
				return false
	for y in range(r.position.y, r.end.y):
		for x in range(r.position.x, r.end.x):
			land[idx(Vector2i(x, y))] = 0
	_reserve(r.grow(1), 1)
	ponds.append({"id": id, "rect": r, "region": region_id})
	return true


func _reserve(r: Rect2i, value: int) -> void:
	for y in range(r.position.y, r.end.y):
		for x in range(r.position.x, r.end.x):
			var t := Vector2i(x, y)
			if in_bounds(t):
				occupied[idx(t)] = value


func _region_center(id: String) -> Vector2i:
	for r in regions:
		if r.id == id:
			return (r.rect as Rect2i).get_center()
	return spawn_tile


## Meandering dirt paths from the clearing towards each discoverable region.
func _build_paths() -> void:
	var rng := _rng("paths")
	var hub := spawn_tile
	for r in REGIONS:
		if r.id == "spawn_clearing":
			continue
		var target := _region_center(r.id)
		var p := Vector2(hub)
		var guard := 0
		while Vector2(p).distance_to(Vector2(target)) > 2.5 and guard < 400:
			guard += 1
			var to := (Vector2(target) - p).normalized()
			var wobble := Vector2(-to.y, to.x) * rng.randf_range(-0.8, 0.8)
			p += (to + wobble).normalized() * 0.6
			var t := Vector2i(roundi(p.x), roundi(p.y))
			if is_land(t) and occupied[idx(t)] == 0:
				path[idx(t)] = 1
	# Remove isolated single path pixels for cleaner autotiling.
	for y in size.y:
		for x in size.x:
			var t := Vector2i(x, y)
			if is_path(t):
				var nb := 0
				for d in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
					nb += int(is_path(t + d))
				if nb == 0:
					path[idx(t)] = 0


## A blocker tile is acceptable if it and its 8 neighbours are free and it is
## not on a path. This guarantees single-tile obstacles never seal off areas.
func _can_block(t: Vector2i) -> bool:
	if is_path(t):
		return false
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			if not is_free(t + Vector2i(dx, dy)):
				return false
	return true


func _place(type: String, id: String, t: Vector2i, region_id: String) -> void:
	occupied[idx(t)] = 1
	objects.append({"type": type, "id": id, "tile": t, "region": region_id})


func _populate_region(r: Dictionary) -> void:
	var rng := _rng(r.id)
	var a: Array = r.rect
	var rect := Rect2i(a[0], a[1], a[2], a[3])
	var counters := {"tree": 0, "berry_bush": 0, "rock": 0}
	var plan := [["tree", int(r.get("trees", 0))], ["berry_bush", int(r.get("bushes", 0))], ["rock", int(r.get("rocks", 0))]]
	for item in plan:
		var type: String = item[0]
		var want: int = item[1]
		var tries := 0
		while counters[type] < want and tries < want * 40:
			tries += 1
			var t := Vector2i(rng.randi_range(rect.position.x, rect.end.x - 1), rng.randi_range(rect.position.y, rect.end.y - 1))
			if r.get("clearing", false) and Vector2(t).distance_to(Vector2(spawn_tile)) < 4.0:
				continue
			if _can_block(t):
				counters[type] += 1
				_place(type, "%s/%s-%02d" % [r.id, type.replace("berry_", ""), counters[type]], t, r.id)
	_scatter_flowers(rng, rect, int(r.get("flowers", 0)))


func _populate_wilds() -> void:
	var rng := _rng("wilds")
	var noise := FastNoiseLite.new()
	noise.seed = seed_value + 7
	noise.frequency = 0.12
	var counters := {"tree": 0, "berry_bush": 0, "rock": 0}
	for i in 900:
		var t := Vector2i(rng.randi_range(2, size.x - 3), rng.randi_range(2, size.y - 3))
		if region_at(t) != "wilds" or not _can_block(t):
			continue
		var density := noise.get_noise_2d(t.x, t.y)
		var type := ""
		if density > 0.15 and counters.tree < 70:
			type = "tree"
		elif density < -0.45 and counters.rock < 10:
			type = "rock"
		elif rng.randf() < 0.012 and counters.berry_bush < 6:
			type = "berry_bush"
		if type != "":
			counters[type] += 1
			_place(type, "wilds/%s-%02d" % [type.replace("berry_", ""), counters[type]], t, "wilds")
	_scatter_flowers(rng, Rect2i(2, 2, size.x - 4, size.y - 4), 120)


func _scatter_flowers(rng: RandomNumberGenerator, rect: Rect2i, count: int) -> void:
	for i in count:
		var t := Vector2i(rng.randi_range(rect.position.x, rect.end.x - 1), rng.randi_range(rect.position.y, rect.end.y - 1))
		if not is_land(t) or is_path(t):
			continue
		# Flowers cluster: draw a few around each chosen tile.
		var clump := rng.randi_range(1, 3)
		for c in clump:
			var pos := Vector2(t * TILE) + Vector2(rng.randf_range(8, 56), rng.randf_range(10, 58))
			decor.append({"key": FLOWER_KEYS[rng.randi() % FLOWER_KEYS.size()], "pos": pos})

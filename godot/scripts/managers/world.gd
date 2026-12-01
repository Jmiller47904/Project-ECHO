class_name World
extends Node2D
## Root of the simulation. Builds the habitat from a WorldLayout, owns the
## interactable registry, the navigation grid, simulation time and
## persistence, and is the single authority on what physically exists.
##
## Command line (after `--`):  --offline  --fresh  --no-autosave
##   --save=user://file.json  --seed=N  --python=http://host:port
##   --speed=N  --start-needs=h,t,e,c

signal object_added(obj: Interactable)
signal saved(path: String)

const TILE := 64
const AUTOSAVE_PATH := "user://echo_world_v2.json"
const SNAPSHOT_PATH := "user://echo_snapshot.json"
const LEGACY_SAVE := "user://echo_world.json"
const SCENES := {
	"tree": preload("res://scenes/resources/tree.tscn"),
	"berry_bush": preload("res://scenes/resources/berry_bush.tscn"),
	"rock": preload("res://scenes/resources/rock.tscn"),
	"water": preload("res://scenes/resources/water_source.tscn"),
	"shelter": preload("res://scenes/buildings/shelter.tscn"),
}
## Structures the agent can build have no scene file; they are plain scripts.
const BUILT_TYPES := ["site", "campfire", "storage", "rain_barrel"]


static func built_script(type: String) -> GDScript:
	match type:
		"site": return ConstructionSite
		"campfire": return Campfire
		"storage": return StorageCache
		"rain_barrel": return RainBarrel
	return null
const AGENT_SCENE := preload("res://scenes/characters/echo_agent.tscn")
const PATH_WEIGHT := 0.8   ## A* cost multiplier on path tiles (paths are faster to walk)

## Day/night. A day is DAY_LENGTH sim seconds; the simulation starts in the
## morning. Night is time_of_day < NIGHT_END or >= NIGHT_START (about 38%).
const DAY_LENGTH := 600.0
const START_TIME := 0.3
const NIGHT_END := 0.2
const NIGHT_START := 0.82
const NIGHT_TINT := Color(0.3, 0.35, 0.58)

## Current daylight 0..1, readable by any node (e.g. campfire glow).
static var light := 1.0
## Whether it is raining now, readable by any node (ponds, rain barrels).
static var raining := false

## Weather: time is cut into RAIN_PERIOD windows and each window rains with
## RAIN_CHANCE, decided by a hash of the seed and the window index. The
## weather is therefore deterministic, needs no save state, and is not known
## to the agent in advance: it can only learn how often it rains.
const RAIN_PERIOD := 150.0
const RAIN_CHANCE := 0.2
const RAIN_TINT := Color(0.82, 0.86, 0.95)

signal night_changed(is_night: bool)
signal weather_changed(is_raining: bool)

## Set before reloading the scene to restore a snapshot (survives reload).
static var pending_restore := ""

var config := {"offline": false, "fresh": false, "autosave": true, "save_path": AUTOSAVE_PATH, "seed": 2026, "python": CognitionClient.DEFAULT_URL, "speed": 1.0, "start_needs": null}
var layout: WorldLayout
var nav := NavGrid.new()
var elapsed := 0.0
var speed := 1.0
var feed: Array[String] = []
var agents: Array[EchoAgent] = []
var placed_serial := 0
var built_serial := 0
## Terrain the agents changed: {"paths": [[x, y], ...], "bridges": [{"pond": id, "tiles": [[x, y], ...]}]}
var terrain_edits := {"paths": [], "bridges": []}
var last_save_msec := -1
## Pause requested by the observer, and pause while a language model decides.
## The tree is paused while either holds, so needs and time stand still while
## ECHO thinks and every action is the model's own choice.
var _user_paused := false
var thinking := false
var last_save_ok := true
var load_note := ""

var _objects: Dictionary = {}   # id -> Interactable
var _tint: CanvasModulate
var _was_night := false
var _was_raining := false
var _rain_window := -1
var _rain_value := false
var _list: Array[Interactable] = []
var _dirty := false
var _save_clock := 0.0

@onready var terrain: TerrainBuilder = $Terrain
@onready var entities: Node2D = $Entities


func _ready() -> void:
	_parse_args()
	_tint = CanvasModulate.new()
	_tint.name = "Daylight"
	add_child(_tint)
	layout = WorldLayout.generate(int(config.seed))
	terrain.build(layout)
	nav.setup(layout.size * TILE)
	var ocean: Array[Vector2i] = []
	for t in terrain.ocean_tiles():
		for c in nav.cells_in_rect(Rect2(Vector2(t * TILE), Vector2(TILE, TILE))):
			ocean.append(c)
	nav.block(ocean)
	_weight_paths(Rect2i(Vector2i.ZERO, layout.size))
	for p in layout.ponds:
		_spawn("water", p.id, (p.rect as Rect2i).position, p.region, false, (p.rect as Rect2i).size)
	for o in layout.objects:
		_spawn(o.type, o.id, o.tile, o.region, false)
	var agent := AGENT_SCENE.instantiate() as EchoAgent
	agent.world = self
	agent.position = nav.cell_center(nav.to_cell(Vector2(layout.spawn_tile * TILE) + Vector2(TILE / 2.0, TILE / 2.0)))
	agent.mind_config(config)
	entities.add_child(agent)
	agents.append(agent)
	_restore_state()
	if config.start_needs is Array:
		var sn: Array = config.start_needs
		agent.needs.load_values({"hunger": sn[0], "thirst": sn[1], "energy": sn[2], "curiosity": sn[3]})
	set_speed(float(config.speed))
	log_line("Simulation initialized — %d objects, %d regions" % [_list.size(), layout.regions.size()])
	if config.has("screenshot"):
		_capture_and_quit(str(config.screenshot))


## Development aid: renders a few seconds, saves the frame to `path`, quits.
func _capture_and_quit(path: String) -> void:
	await get_tree().create_timer(4.0, true, false, true).timeout
	var img := get_viewport().get_texture().get_image()
	print("Screenshot ", path, " -> ", img.save_png(path))
	get_tree().quit()


func _parse_args() -> void:
	for a in OS.get_cmdline_user_args():
		var kv := a.trim_prefix("--").split("=", true, 1)
		var k := kv[0]
		var v := kv[1] if kv.size() > 1 else ""
		match k:
			"offline": config.offline = true
			"fresh": config.fresh = true
			"no-autosave": config.autosave = false
			"save": config.save_path = v
			"seed": config.seed = int(v)
			"python": config.python = v
			"speed": config.speed = float(v)
			"screenshot": config["screenshot"] = v
			"start-needs":
				var parts := v.split(",")
				if parts.size() == 4:
					config.start_needs = [float(parts[0]), float(parts[1]), float(parts[2]), float(parts[3])]


func _physics_process(delta: float) -> void:
	elapsed += delta
	var rain := is_raining()
	raining = rain
	if rain != _was_raining:
		_was_raining = rain
		log_line("Rain begins to fall" if rain else "The rain stops")
		weather_changed.emit(rain)
	for obj in _list:
		obj.simulate(delta)
	var night := is_night()
	if night != _was_night:
		_was_night = night
		log_line("Night falls (day %d)" % day_number() if night else "Morning of day %d" % day_number())
		night_changed.emit(night)
	light = light_level()
	if _tint != null:
		_tint.color = NIGHT_TINT.lerp(Color.WHITE, light) * (RAIN_TINT if raining else Color.WHITE)


# --- clock ---------------------------------------------------------------

func is_raining() -> bool:
	if layout == null:
		return false
	var window := int(floor(elapsed / RAIN_PERIOD))
	if window != _rain_window:
		# A seeded generator per window: string hashes of neighbouring windows
		# are nearly sequential in Godot, so hashing alone would never rain.
		var rng := RandomNumberGenerator.new()
		rng.seed = hash(layout.seed_value) ^ (window * 2654435761)
		_rain_window = window
		_rain_value = rng.randf() < RAIN_CHANCE
	return _rain_value


func time_of_day() -> float:
	return fposmod(elapsed / DAY_LENGTH + START_TIME, 1.0)


func day_number() -> int:
	return int(floor(elapsed / DAY_LENGTH + START_TIME)) + 1


func is_night() -> bool:
	var t := time_of_day()
	return t < NIGHT_END or t >= NIGHT_START


## 1 in full day, 0 in deep night, with linear dawn and dusk.
func light_level() -> float:
	var t := time_of_day()
	if t < NIGHT_END - 0.03 or t >= NIGHT_START + 0.04:
		return 0.0
	if t < NIGHT_END + 0.08:
		return clampf((t - (NIGHT_END - 0.03)) / 0.11, 0.0, 1.0)
	if t >= NIGHT_START - 0.07:
		return clampf(((NIGHT_START + 0.04) - t) / 0.11, 0.0, 1.0)
	return 1.0


func phase_name() -> String:
	var t := time_of_day()
	if is_night():
		return "night"
	if t < NIGHT_END + 0.08:
		return "dawn"
	if t >= NIGHT_START - 0.07:
		return "dusk"
	return "day"


func clock_text() -> String:
	var minutes := int(time_of_day() * 24.0 * 60.0)
	return "Day %d · %02d:%02d %s%s" % [day_number(), minutes / 60, minutes % 60, phase_name(), " · rain" if raining else ""]


func _process(delta: float) -> void:
	# Autosave in real time so a slow simulation still persists regularly.
	_save_clock += delta / maxf(Engine.time_scale, 0.001)
	if config.autosave and (_save_clock > 10.0 or (_dirty and _save_clock > 3.0)):
		save_to(config.save_path)


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and config.autosave and layout != null:
		save_to(config.save_path)


# --- registry ------------------------------------------------------------

func interactables() -> Array[Interactable]:
	return _list


func get_object(id: String) -> Interactable:
	return _objects.get(id, null)


func primary_agent() -> EchoAgent:
	return agents[0] if not agents.is_empty() else null


func _spawn(type: String, id: String, origin: Vector2i, region_id: String, placed: bool, size: Vector2i = Vector2i.ZERO, extra: Dictionary = {}) -> Interactable:
	var obj: Interactable
	if type == "house":
		obj = SCENES.shelter.instantiate() as Interactable
		obj.configure({"variant": "house"})
	elif SCENES.has(type):
		obj = SCENES[type].instantiate() as Interactable
	else:
		obj = built_script(type).new() as Interactable
	obj.configure(extra)
	obj.object_id = id
	obj.region = region_id
	obj.placed_by_observer = placed
	obj.built = bool(extra.get("built", false))
	if size != Vector2i.ZERO:
		obj.footprint = size
	obj.place(origin)
	entities.add_child(obj)
	nav.block(nav.cells_in_rect(obj.blocked_rect()))
	_objects[id] = obj
	_list.append(obj)
	obj.state_changed.connect(func(_o): mark_dirty())
	object_added.emit(obj)
	return obj


# --- observer placement --------------------------------------------------

## Validates whether an object of `type` may be placed with its footprint at
## `origin`. Returns {ok, reason}. Placement must not overlap water, other
## objects, paths are allowed only for bushes, and nothing may be placed on
## top of an agent.
func can_place(type: String, origin: Vector2i) -> Dictionary:
	var size := Vector2i(2, 2) if type == "water" else Vector2i.ONE
	var r := Rect2i(origin, size)
	var check := r.grow(1) if type == "water" else r
	for y in range(check.position.y, check.end.y):
		for x in range(check.position.x, check.end.x):
			var t := Vector2i(x, y)
			if not layout.is_land(t):
				return {"ok": false, "reason": "needs dry land" + (" with a 1-tile shore" if type == "water" else "")}
	var rect_px := Rect2(Vector2(r.position * TILE), Vector2(r.size * TILE))
	for c in nav.cells_in_rect(rect_px.grow(-1)):
		if not nav.walkable(c):
			return {"ok": false, "reason": "space is occupied"}
	for a in agents:
		if rect_px.grow(16).has_point(a.global_position):
			return {"ok": false, "reason": "the agent is standing there"}
	if type != "berry_bush" and type != "water":
		for y in range(r.position.y, r.end.y):
			for x in range(r.position.x, r.end.x):
				if layout.is_path(Vector2i(x, y)):
					return {"ok": false, "reason": "would block a path"}
	return {"ok": true, "reason": ""}


func place_object(type: String, origin: Vector2i) -> Interactable:
	var v := can_place(type, origin)
	if not v.ok:
		log_line("Observer: cannot place %s here (%s)" % [type, v.reason])
		return null
	placed_serial += 1
	var id := "placed/%s-%03d" % [type.replace("berry_", ""), placed_serial]
	var obj := _create_placed(type, id, origin)
	log_line("Observer placed a %s" % obj.label)
	mark_dirty()
	return obj


func _create_placed(type: String, id: String, origin: Vector2i, extra: Dictionary = {}) -> Interactable:
	var region_id := layout.region_at(origin)
	if extra.get("built", false):
		return _spawn(type, id, origin, region_id, false, Vector2i.ZERO, extra)
	if type == "water":
		var r := Rect2i(origin, Vector2i(2, 2))
		layout.add_pond(id, r, region_id)
		terrain.refresh_rect(r)
		return _spawn("water", id, origin, region_id, true, r.size)
	return _spawn(type, id, origin, region_id, true)


# --- construction (agent-made changes) ----------------------------------

## Whether a structure of `size` tiles may be built at `origin`: dry land
## all around it, nothing within one tile (so it can never seal a passage or
## block a door), not on a path, and not on top of an agent.
func can_build(size: Vector2i, origin: Vector2i) -> Dictionary:
	var r := Rect2i(origin, size)
	var ring := r.grow(1)
	for y in range(ring.position.y, ring.end.y):
		for x in range(ring.position.x, ring.end.x):
			var t := Vector2i(x, y)
			if not layout.is_land(t):
				return {"ok": false, "reason": "needs dry land around it"}
			for c in nav.cells_in_rect(Rect2(Vector2(t * TILE), Vector2(TILE, TILE))):
				if not nav.walkable(c):
					return {"ok": false, "reason": "too close to something"}
			if r.has_point(t) and layout.is_path(t):
				return {"ok": false, "reason": "would block a path"}
	var rect_px := Rect2(Vector2(r.position * TILE), Vector2(r.size * TILE))
	for a in agents:
		if rect_px.grow(16).has_point(a.global_position):
			return {"ok": false, "reason": "an agent is standing there"}
	return {"ok": true, "reason": ""}


func start_site(blueprint: String, origin: Vector2i) -> ConstructionSite:
	var bp := Blueprints.get_bp(blueprint)
	if bp.get("kind", "") != "structure":
		return null
	var s: Array = bp.size
	if not can_build(Vector2i(int(s[0]), int(s[1])), origin).ok:
		return null
	built_serial += 1
	var id := "built/site-%s-%03d" % [blueprint, built_serial]
	var site := _spawn("site", id, origin, layout.region_at(origin), false, Vector2i.ZERO, {"built": true, "blueprint": blueprint}) as ConstructionSite
	log_line("Construction started: %s" % site.label)
	mark_dirty()
	return site


## Replaces a finished site with its structure. Returns the new object.
func finish_construction(site: ConstructionSite) -> Interactable:
	var bp := Blueprints.get_bp(site.blueprint)
	var origin := site.tile_origin
	var result := str(bp.get("result", ""))
	var blueprint := site.blueprint
	remove_object(site)
	built_serial += 1
	var id := "built/%s-%03d" % [blueprint, built_serial]
	var extra := {"built": true, "blueprint": blueprint, "cultivated": bp.get("cultivated", false), "planted": bp.get("planted", false)}
	var obj := _spawn(result, id, origin, layout.region_at(origin), false, Vector2i.ZERO, extra)
	if obj is BerryBush:
		# A planted patch starts bare and grows berries.
		obj.quantity = 0.0
		obj.refresh_visual()
	log_line("Built %s" % Blueprints.article(blueprint))
	mark_dirty()
	return obj


func remove_object(obj: Interactable) -> void:
	if not _objects.has(obj.object_id):
		return
	nav.unblock(nav.cells_in_rect(obj.blocked_rect()))
	_objects.erase(obj.object_id)
	_list.erase(obj)
	obj.queue_free()
	mark_dirty()


## Turns land tiles into path. Returns how many tiles changed.
func lay_path(tiles: Array, record := true) -> int:
	var changed: Array = []
	var bounds := Rect2i()
	for t in tiles:
		var tile := Vector2i(int(t[0]), int(t[1])) if t is Array else (t as Vector2i)
		if not layout.is_land(tile) or layout.is_path(tile):
			continue
		layout.path[layout.idx(tile)] = 1
		changed.append([tile.x, tile.y])
		bounds = Rect2i(tile, Vector2i.ONE) if bounds.size == Vector2i.ZERO else bounds.merge(Rect2i(tile, Vector2i.ONE))
	if changed.is_empty():
		return 0
	terrain.refresh_rect(bounds)
	_weight_paths(bounds)
	if record:
		terrain_edits.paths.append_array(changed)
		mark_dirty()
	return changed.size()


func build_bridge(pond_id: String, tiles: Array, record := true) -> bool:
	var water := get_object(pond_id) as WaterSource
	var list: Array = []
	for t in tiles:
		list.append(Vector2i(int(t[0]), int(t[1])) if t is Array else (t as Vector2i))
	if water == null or not water.can_bridge(list):
		return false
	water.add_bridge(list, nav)
	if record:
		terrain_edits.bridges.append({"pond": pond_id, "tiles": list.map(func(v): return [v.x, v.y])})
		mark_dirty()
	return true


func apply_terrain_edits(edits: Variant) -> void:
	if not edits is Dictionary:
		return
	var paths: Variant = edits.get("paths", [])
	if paths is Array:
		var valid: Array = paths.filter(func(t): return t is Array and t.size() == 2)
		lay_path(valid, false)
		terrain_edits.paths = valid.duplicate()
	var bridges: Variant = edits.get("bridges", [])
	if bridges is Array:
		for b in bridges:
			if b is Dictionary and b.get("tiles") is Array and build_bridge(str(b.get("pond", "")), b.tiles, false):
				terrain_edits.bridges.append(b)


func _weight_paths(r: Rect2i) -> void:
	for y in range(r.position.y, r.end.y):
		for x in range(r.position.x, r.end.x):
			var t := Vector2i(x, y)
			if layout.is_path(t):
				nav.set_weight(nav.cells_in_rect(Rect2(Vector2(t * TILE), Vector2(TILE, TILE))), PATH_WEIGHT)


# --- feed / time ---------------------------------------------------------

func log_line(s: String) -> void:
	feed.push_front("[%s] %s" % [format_time(elapsed), s])
	if feed.size() > 8:
		feed.pop_back()
	print("[ECHO] ", s)


static func format_time(t: float) -> String:
	var s := int(t)
	return "%02d:%02d:%02d" % [s / 3600, (s / 60) % 60, s % 60]


func set_speed(s: float) -> void:
	speed = clampf(s, 0.25, 8.0)
	Engine.time_scale = speed


func set_paused(p: bool) -> void:
	_user_paused = p
	get_tree().paused = _user_paused or thinking


func is_paused() -> bool:
	return _user_paused


func set_thinking(t: bool) -> void:
	thinking = t
	if is_inside_tree():
		get_tree().paused = _user_paused or thinking


func mark_dirty() -> void:
	_dirty = true


# --- persistence ---------------------------------------------------------

func save_to(path: String) -> bool:
	_save_clock = 0.0
	_dirty = false
	last_save_ok = SaveManager.write(path, SaveManager.capture(self))
	last_save_msec = Time.get_ticks_msec()
	if last_save_ok:
		saved.emit(path)
	return last_save_ok


func save_snapshot() -> bool:
	var ok := save_to(SNAPSHOT_PATH)
	if config.autosave:
		save_to(config.save_path)
	log_line("Snapshot saved" if ok else "Snapshot save FAILED")
	return ok


## Restores the snapshot by rebuilding the scene from scratch, so no stale
## runtime state can leak into the restored world.
func restore_snapshot() -> void:
	if not FileAccess.file_exists(SNAPSHOT_PATH):
		log_line("No snapshot to restore yet")
		return
	pending_restore = SNAPSHOT_PATH
	get_tree().paused = false
	get_tree().reload_current_scene()


func _restore_state() -> void:
	var path: String = pending_restore if pending_restore != "" else config.save_path
	var from_snapshot := pending_restore != ""
	pending_restore = ""
	if config.fresh and not from_snapshot:
		load_note = "fresh world"
		return
	var data := SaveManager.read(path)
	if not data.is_empty():
		SaveManager.apply(self, data)
		load_note = "restored snapshot" if from_snapshot else "resumed autosave"
		if from_snapshot and config.autosave:
			save_to(config.save_path)
		return
	var legacy := SaveManager.read(LEGACY_SAVE)
	if not legacy.is_empty() and not legacy.has("version"):
		SaveManager.migrate_v1(self, legacy)
		load_note = "migrated v0.1 identity"
		return
	load_note = "new world"

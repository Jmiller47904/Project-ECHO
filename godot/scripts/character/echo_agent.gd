class_name EchoAgent
extends CharacterBody2D
## The autonomous character. Owns its body, drives, perception, spatial and
## episodic memory, and the execution of whatever action its mind selects.
##
## Lifecycle: idle -> thinking -> moving -> acting|resting -> idle.
## The agent never moves by input and never teleports: every move is a
## move_and_slide() along a validated path, with stuck detection, bounded
## re-planning and failure reporting.
##
## Everything world-specific is reached through `world` (World), so several
## agents can share one world later; each has its own id, memory and mind.

signal action_started(agent: EchoAgent, candidate: Dictionary)
signal action_finished(agent: EchoAgent, action: String, success: bool, note: String)

const TILE := 64
const SPEED := 150.0
const PERCEPTION_TILES := 5.5
const CLEARANCE := 11.0
const ACTION_TIME := {"eat": 2.2, "drink": 2.4, "gather": 2.6, "inspect": 1.8, "explore": 0.9, "rest": 6.0}
const SHELTER_REST_TIME := 8.0
const CARRY_CAP := {"berries": 3, "wood": 4, "stone": 3}
const ITEM_FOR := {"food": "berries", "wood": "wood", "stone": "stone"}
const MAX_REPATHS := 3
const MAX_PER_KIND := 5
const CRITICAL_NEED := 88.0
## Animation fallbacks used when the sprite set lacks a dedicated clip.
const ANIM_FALLBACK := {
	"eat": ["eat", "gather_food", "interact", "idle"],
	"drink": ["drink", "interact", "idle"],
	"rest": ["rest", "idle"],
	"gather_wood": ["gather_wood", "interact", "idle"],
	"gather_stone": ["gather_stone", "interact", "idle"],
	"gather_food": ["gather_food", "interact", "idle"],
	"interact": ["interact", "idle"],
	"walk_wood": ["walk_wood", "walk"],
	"idle_wood": ["idle_wood", "idle"],
	"walk": ["walk", "idle"],
	"idle": ["idle"],
}

@export var agent_id := "echo-01"
@export var display_name := "Echo"

var world: World
var needs := Needs.new()
var journal := MemoryJournal.new()
var mind: CognitionClient
var inventory := {"berries": 0, "wood": 0, "stone": 0}

## Spatial memory. known: id -> last perceived metadata plus personal notes
## (last_seen, visits, inspected, unreachable_until).
var known: Dictionary = {}
var seen := PackedByteArray()      # per tile: has been within perception
var visited := PackedByteArray()   # per tile: has been stood on
var visited_regions: Dictionary = {}

var state := "idle"
var action: Dictionary = {}
var goal := "Orient"
var reason := "Waking up"
var decision_source := "-"
var destination := Vector2.INF
var waypoints := PackedVector2Array()
var wp_index := 0
var offered: Array = []
var anim_name := "idle"
var inside_shelter := false

var _target: Interactable
var _dest_cell := Vector2i(-1, -1)
var _decide_timer := 0.5
var _sense_timer := 0.0
var _act_timer := 0.0
var _act_total := 0.0
var _stuck_timer := 0.0
var _stuck_anchor := Vector2.ZERO
var _repaths := 0
var _move_time := 0.0
var _move_budget := 0.0
var _last_tile := Vector2i(-999, -999)
var _facing := 1.0
var _body: AnimatedSprite2D
var _zzz: Label
var _anims: Dictionary
var _quiet := false  # suppress discovery memories while restoring a save
var _mind_cfg: Dictionary = {}


## Called by the world before the agent enters the tree.
func mind_config(cfg: Dictionary) -> void:
	_mind_cfg = cfg


func _ready() -> void:
	journal.agent_id = agent_id
	motion_mode = CharacterBody2D.MOTION_MODE_FLOATING
	collision_layer = 2
	collision_mask = 1
	var cs := CollisionShape2D.new()
	var circle := CircleShape2D.new()
	circle.radius = 10.0
	cs.shape = circle
	cs.position = Vector2(0, -4)
	cs.name = "Feet"
	add_child(cs)
	_anims = SpriteLibrary.animation_set("pawn")
	_body = AnimatedSprite2D.new()
	_body.name = "Body"
	_body.sprite_frames = _anims.frames
	_body.centered = false
	_body.offset = -_anims.anchor
	add_child(_body)
	_zzz = Label.new()
	_zzz.text = "z z"
	_zzz.position = Vector2(14, -86)
	_zzz.add_theme_font_size_override("font_size", 14)
	_zzz.modulate = Color(1, 1, 1, 0.85)
	_zzz.visible = false
	add_child(_zzz)
	mind = CognitionClient.new()
	mind.name = "Mind"
	mind.journal = journal
	mind.enabled = not bool(_mind_cfg.get("offline", false))
	mind.base_url = str(_mind_cfg.get("python", CognitionClient.DEFAULT_URL))
	add_child(mind)
	mind.decided.connect(_on_decided)
	var n := world.layout.size.x * world.layout.size.y
	if seen.size() != n:
		seen.resize(n)
		seen.fill(0)
	if visited.size() != n:
		visited.resize(n)
		visited.fill(0)
	_play("idle")


func tile() -> Vector2i:
	return Vector2i(floori(global_position.x / TILE), floori((global_position.y - 1.0) / TILE))


func nav_cell() -> Vector2i:
	return world.nav.nearest_walkable(world.nav.to_cell(global_position))


func context() -> Dictionary:
	var t := tile()
	return {"sim_time": world.elapsed, "needs": needs.snapshot(), "x": t.x, "y": t.y}


func remember(note: String, action_name: String = "notice", target: String = "", success: bool = true) -> void:
	if _quiet:
		return
	journal.record("memory", action_name, target, success, note, context())
	world.log_line(note)


# --- main loop -----------------------------------------------------------

func _physics_process(delta: float) -> void:
	needs.tick(delta, state == "moving", state == "resting")
	_sense_timer -= delta
	if _sense_timer <= 0.0:
		_sense_timer = 0.25
		sense()
	if state in ["moving", "acting", "resting"]:
		_check_critical_interrupt()
	match state:
		"idle":
			_decide_timer -= delta
			if _decide_timer <= 0.0:
				_decide()
		"moving":
			_follow(delta)
		"acting", "resting":
			velocity = Vector2.ZERO
			_act_timer -= delta
			if state == "resting" and _target == null:
				_body.speed_scale = 0.45
			if _act_timer <= 0.0:
				_complete()
	_update_tile_memory()
	_update_animation()


## Abandons the current activity when hunger or thirst becomes critical and
## the activity does not address it, so a long rest or detour cannot let the
## agent dehydrate. The abandoned action is recorded as a failed outcome.
func _check_critical_interrupt() -> void:
	var a := str(action.get("action", ""))
	for pair in [["thirst", "drink"], ["hunger", "eat"]]:
		if float(needs.values[pair[0]]) < CRITICAL_NEED:
			continue
		if a == pair[1] or (a == "search" and action.get("need") == pair[0]):
			continue
		_finish(false, "Abandoned %s because %s became critical" % [a, pair[0]], "interrupted")
		_decide_timer = 0.0
		return


# --- perception ----------------------------------------------------------

## Perceives interactables inside the perception radius. New objects become
## known only through this path, including ones placed by the observer.
func sense() -> Array:
	var visible: Array = []
	var radius := PERCEPTION_TILES * TILE
	for obj: Interactable in world.interactables():
		if obj.center().distance_to(global_position) > radius + maxf(obj.footprint.x, obj.footprint.y) * TILE * 0.5:
			continue
		var entry := obj.describe()
		visible.append(entry)
		var id: String = obj.object_id
		var mine: Dictionary = known.get(id, {})
		if mine.is_empty():
			mine = {"visits": 0, "inspected": false, "unreachable_until": -1.0, "last_visit": -1e9}
			var where := world.layout.region_name(obj.region)
			remember("Discovered a %s in %s" % [obj.label, where] if obj.kind != "water" else "Located a water source in %s" % where, "discover", id)
		for k in entry:
			mine[k] = entry[k]
		mine["last_seen"] = world.elapsed
		known[id] = mine
	return visible


func _update_tile_memory() -> void:
	var t := tile()
	if t == _last_tile:
		return
	_last_tile = t
	var L := world.layout
	if not L.in_bounds(t):
		return
	visited[L.idx(t)] = 1
	var r := int(ceil(PERCEPTION_TILES))
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			var p := t + Vector2i(dx, dy)
			if L.in_bounds(p) and Vector2(dx, dy).length() <= PERCEPTION_TILES:
				seen[L.idx(p)] = 1
	var rid := L.region_at(t)
	if not visited_regions.has(rid):
		visited_regions[rid] = world.elapsed
		if visited_regions.size() == 1:
			remember("Became aware of my surroundings in %s" % L.region_name(rid), "arrive", rid)
		else:
			remember("Explored an unfamiliar area: %s" % L.region_name(rid), "enter_region", rid)


func explored_fraction() -> float:
	var land := 0
	var s := 0
	var L := world.layout
	for i in L.land.size():
		if L.land[i] == 1:
			land += 1
			s += seen[i]
	return float(s) / maxf(1.0, land)


# --- deciding ------------------------------------------------------------

func _decide() -> void:
	var visible := sense()
	offered = build_candidates()
	state = "thinking"
	var t := tile()
	var payload := {
		"needs": needs.snapshot(), "visible": visible, "position": {"x": t.x, "y": t.y},
		"inventory": inventory.duplicate(), "goal": goal,
	}
	mind.request_decision(agent_id, payload, offered, needs.snapshot())


func _on_decided(c: Dictionary, why: String, source: String) -> void:
	if state != "thinking":
		return
	decision_source = source
	start_action(c, why)


## Every candidate offered to cognition is feasible *as far as the agent
## knows*: the target is remembered, believed available and has a path.
func build_candidates() -> Array:
	var list: Array = [{"action": "rest", "target": "self", "distance": 0, "x": tile().x, "y": tile().y, "affordance": 1.0, "kind": "self"}]
	if inventory.berries > 0:
		list.append({"action": "eat", "target": "inventory", "distance": 0, "x": tile().x, "y": tile().y, "affordance": 0.75, "kind": "inventory", "resource": "food"})
	var start := nav_cell()
	if start.x < 0:
		return list
	var ids := known.keys()
	ids.sort_custom(func(a, b): return _known_dist(a) < _known_dist(b))
	# Cap per kind, so the nearest water, food and shelter are always offered
	# even when the agent is surrounded by trees and rocks.
	var per_kind := {}
	for id in ids:
		var belief: Dictionary = known[id]
		var kind := str(belief.get("kind", ""))
		if int(per_kind.get(kind, 0)) >= MAX_PER_KIND:
			continue
		if float(belief.get("unreachable_until", -1.0)) > world.elapsed:
			continue
		var acts := _wanted_actions(belief)
		if acts.is_empty():
			continue
		var obj := world.get_object(id)
		if obj == null:
			continue
		per_kind[kind] = int(per_kind.get(kind, 0)) + 1
		var route := route_to(obj, start)
		if route.is_empty():
			belief["unreachable_until"] = world.elapsed + 45.0
			if not belief.get("noted_unreachable", false):
				belief["noted_unreachable"] = true
				remember("The %s at %d,%d looks unreachable from here" % [obj.label, belief.x, belief.y], "unreachable", id, false)
			continue
		var dist := roundi(route.length / TILE)
		for a in acts:
			var aff := 1.0
			if a == "rest" and belief.kind == "shelter":
				aff = 1.6
			list.append({"action": a, "target": id, "distance": dist, "x": belief.x, "y": belief.y, "affordance": aff, "kind": belief.kind, "resource": belief.get("resource", "")})
	# A pressing need with no known way to satisfy it makes exploring a search.
	var search := _unmet_need(list)
	for e in _frontier(start):
		list.append(e)
		if search != "":
			# Same destination, offered as a search driven by the unmet need.
			var s: Dictionary = e.duplicate()
			s["action"] = "search"
			s["need"] = search
			list.append(s)
	return list


## "thirst" or "hunger" if that drive is pressing (>= 40) and no candidate
## can satisfy it, else "".
func _unmet_need(list: Array) -> String:
	for pair in [["thirst", "drink"], ["hunger", "eat"]]:
		if float(needs.values[pair[0]]) < 40.0:
			continue
		if not list.any(func(c): return c.action == pair[1]):
			return pair[0]
	return ""


func _known_dist(id: String) -> float:
	var b: Dictionary = known[id]
	return Vector2(tile()).distance_to(Vector2(b.x, b.y))


func _wanted_actions(belief: Dictionary) -> Array:
	var out: Array = []
	var avail: bool = belief.get("available", false)
	for a in belief.get("actions", []):
		match a:
			"eat":
				if avail: out.append(a)
			"drink", "rest":
				out.append(a)
			"gather":
				var item: String = ITEM_FOR.get(belief.get("resource", ""), "")
				if avail and item != "" and inventory[item] < CARRY_CAP[item]:
					out.append(a)
			"inspect":
				if not belief.get("inspected", false):
					out.append(a)
	return out


## Shortest route to any interaction cell of `obj`: {cells, length} or {}.
func route_to(obj: Interactable, start: Vector2i) -> Dictionary:
	var spots := obj.interaction_cells(world.nav)
	spots.sort_custom(func(a, b): return Vector2(a - start).length_squared() < Vector2(b - start).length_squared())
	var tries := 0
	for s in spots:
		tries += 1
		if tries > 4:
			break
		var cells := world.nav.cell_path(start, s)
		if not cells.is_empty():
			return {"cells": cells, "length": NavGrid.path_length(cells)}
	return {}


## Exploration targets favour unseen land and unvisited regions.
func _frontier(start: Vector2i) -> Array:
	var L := world.layout
	var here := tile()
	var scored: Array = []
	for i in 50:
		var ang := randf() * TAU
		var dist := randf_range(4.0, 15.0)
		var t := here + Vector2i(roundi(cos(ang) * dist), roundi(sin(ang) * dist))
		if not L.is_land(t):
			continue
		var unseen := 0
		for dy in range(-2, 3):
			for dx in range(-2, 3):
				var p := t + Vector2i(dx, dy)
				if L.is_land(p) and seen[L.idx(p)] == 0:
					unseen += 1
		var new_region := 6.0 if not visited_regions.has(L.region_at(t)) else 0.0
		var not_stood := 1.5 if visited[L.idx(t)] == 0 else 0.0
		scored.append({"t": t, "s": unseen * 0.6 + new_region + not_stood + randf() * 2.0 - dist * 0.12})
	scored.sort_custom(func(a, b): return a.s > b.s)
	var out: Array = []
	for e in scored:
		if out.size() >= 2:
			break
		var goal_cell := world.nav.nearest_walkable(world.nav.to_cell(Vector2(e.t * TILE) + Vector2(TILE / 2.0, TILE / 2.0)), 1)
		if goal_cell.x < 0:
			continue
		var cells := world.nav.cell_path(start, goal_cell)
		if cells.is_empty():
			continue
		out.append({"action": "explore", "target": "%d,%d" % [e.t.x, e.t.y], "distance": roundi(NavGrid.path_length(cells) / TILE), "x": e.t.x, "y": e.t.y, "affordance": 1.0, "kind": "place"})
	return out


# --- acting --------------------------------------------------------------

func start_action(c: Dictionary, why: String) -> void:
	action = c.duplicate()
	reason = why
	goal = LocalPolicy.goal_for(c)
	_target = null
	_repaths = 0
	destination = Vector2.INF
	action_started.emit(self, action)
	var target: String = c.target
	if target == "self":
		_begin_timed("resting", ACTION_TIME.rest)
		return
	if target == "inventory":
		_begin_timed("acting", ACTION_TIME.eat)
		return
	var start := nav_cell()
	if c.action == "explore" or c.action == "search":
		var parts := target.split(",")
		var t := Vector2i(int(parts[0]), int(parts[1]))
		_dest_cell = world.nav.nearest_walkable(world.nav.to_cell(Vector2(t * TILE) + Vector2(TILE / 2.0, TILE / 2.0)), 1)
		var cells: Array[Vector2i] = []
		if _dest_cell.x >= 0:
			cells = world.nav.cell_path(start, _dest_cell)
		if cells.is_empty():
			_finish(false, "Could not find a way to the unexplored spot at %s" % target)
			return
		_set_path(cells)
		return
	var obj := world.get_object(target)
	if obj == null:
		known.erase(target)
		_finish(false, "Went looking for a remembered place that no longer exists")
		return
	_target = obj
	var route := route_to(obj, start)
	if route.is_empty():
		_mark_unreachable(target)
		_finish(false, "Attempted to reach an inaccessible %s" % obj.label)
		return
	var cells: Array[Vector2i] = route.cells
	_dest_cell = cells[cells.size() - 1]
	_set_path(cells)


func _set_path(cells: Array[Vector2i]) -> void:
	waypoints = world.nav.smooth(cells, global_position, CLEARANCE)
	wp_index = 0
	destination = world.nav.cell_center(cells[cells.size() - 1])
	state = "moving"
	_move_time = 0.0
	_move_budget = NavGrid.path_length(cells) / SPEED * 2.5 + 4.0
	_stuck_timer = 0.0
	_stuck_anchor = global_position


func _follow(delta: float) -> void:
	if wp_index >= waypoints.size():
		velocity = Vector2.ZERO
		_arrive()
		return
	var to := waypoints[wp_index] - global_position
	if to.length() < 2.0:
		wp_index += 1
		return
	# Never overshoot a waypoint, but always move through physics.
	velocity = to.limit_length(SPEED * delta) / maxf(delta, 0.0001)
	if absf(to.x) > 2.0:
		_facing = signf(to.x)
	move_and_slide()
	_move_time += delta
	_stuck_timer += delta
	if _stuck_timer >= 1.0:
		if global_position.distance_to(_stuck_anchor) < 10.0:
			_recover("stuck")
			return
		_stuck_timer = 0.0
		_stuck_anchor = global_position
	if _move_time > _move_budget:
		_recover("route took too long")


## Failed-path recovery: re-plan from the current position a bounded number
## of times, then give up and report the failure as an experience.
func _recover(why: String) -> void:
	_repaths += 1
	if _repaths > MAX_REPATHS:
		var what: String = _target.label if _target != null else "destination"
		if _target != null:
			_mark_unreachable(_target.object_id)
		_finish(false, "Got stuck trying to reach a %s and gave up (%s)" % [what, why])
		return
	var start := nav_cell()
	var cells: Array[Vector2i] = []
	if _target != null and is_instance_valid(_target):
		var route := route_to(_target, start)
		if not route.is_empty():
			cells = route.cells
	elif _dest_cell.x >= 0:
		cells = world.nav.cell_path(start, _dest_cell)
	if cells.is_empty():
		if _target != null:
			_mark_unreachable(_target.object_id)
		_finish(false, "Attempted to reach an inaccessible %s" % (_target.label if _target != null else "spot"))
		return
	_set_path(cells)


func _mark_unreachable(id: String) -> void:
	if known.has(id):
		known[id]["unreachable_until"] = world.elapsed + 45.0


func _arrive() -> void:
	if action.action == "explore" or action.action == "search":
		_begin_timed("acting", ACTION_TIME.explore)
		return
	if _target == null or not is_instance_valid(_target):
		_finish(false, "The target vanished before I arrived")
		return
	_facing = signf(_target.center().x - global_position.x) if absf(_target.center().x - global_position.x) > 4 else _facing
	var id := _target.object_id
	var belief: Dictionary = known.get(id, {})
	if int(belief.get("visits", 0)) > 0 and world.elapsed - float(belief.get("last_visit", -1e9)) > 60.0:
		remember("Returned to a previously discovered %s" % _target.label, "return", id)
	belief["visits"] = int(belief.get("visits", 0)) + 1
	belief["last_visit"] = world.elapsed
	if not _target.can_perform(action.action, self):
		sense()
		_finish(false, "Found the %s unable to provide %s (depleted)" % [_target.label, action.action])
		return
	if action.action == "rest":
		inside_shelter = true
		_body.visible = false
		_begin_timed("resting", SHELTER_REST_TIME)
		return
	_begin_timed("acting", ACTION_TIME.get(action.action, 2.0))


func _begin_timed(new_state: String, duration: float) -> void:
	state = new_state
	velocity = Vector2.ZERO
	_act_total = duration
	_act_timer = duration


func _complete() -> void:
	var a: String = action.action
	var target: String = action.target
	if target == "self":
		needs.satisfy("rest", 1.0)
		_finish(true, "Rested on the grass")
		return
	if target == "inventory":
		if inventory.berries > 0:
			inventory.berries -= 1
			needs.satisfy("eat", 0.75)
			_finish(true, "Ate carried berries")
		else:
			_finish(false, "Reached for berries but had none")
		return
	if a == "explore" or a == "search":
		needs.satisfy("explore")
		if a == "search":
			_finish(true, "Searched for %s around %s" % ["water" if action.get("need") == "thirst" else "food", target])
		else:
			_finish(true, "Surveyed the area around %s" % target)
		return
	if _target == null or not is_instance_valid(_target):
		_finish(false, "The target vanished")
		return
	var result: Dictionary = _target.perform(a, self)
	var ok: bool = result.get("success", false)
	if ok:
		var effect: float = result.get("effect", 1.0)
		match a:
			"eat", "drink", "rest", "inspect":
				needs.satisfy(a, effect)
			"gather":
				needs.satisfy("gather")
				var y: Dictionary = result.get("yield", {})
				for item in y:
					inventory[item] = mini(CARRY_CAP.get(item, 99), int(inventory.get(item, 0)) + int(y[item]))
		if a == "inspect" and known.has(target):
			known[target]["inspected"] = true
	_finish(ok, str(result.get("note", "")))


## kind "interrupted" is logged but excluded from experience-based preference.
func _finish(success: bool, note: String, kind: String = "outcome") -> void:
	var a := str(action.get("action", "none"))
	var target := str(action.get("target", ""))
	journal.record(kind, a, target, success, note if note != "" else ("Completed " if success else "Failed ") + a, context())
	world.log_line(("✓ " if success else "✗ ") + note)
	action_finished.emit(self, a, success, note)
	if inside_shelter:
		inside_shelter = false
		_body.visible = true
	action.clear()
	_target = null
	waypoints = PackedVector2Array()
	destination = Vector2.INF
	state = "idle"
	_decide_timer = 0.4
	sense()
	world.mark_dirty()


## Shelter hook: hands over stored materials (not food).
func take_storable() -> Dictionary:
	var out := {}
	for item in ["wood", "stone"]:
		if inventory[item] > 0:
			out[item] = inventory[item]
			inventory[item] = 0
	return out


# --- animation -----------------------------------------------------------

func _update_animation() -> void:
	var want := "idle"
	var carrying: bool = inventory.wood > 0
	match state:
		"moving":
			want = "walk_wood" if carrying else "walk"
		"acting":
			var a := str(action.get("action", ""))
			match a:
				"eat":
					# Pick from the bush first, then eat.
					want = "gather_food" if action.get("target") != "inventory" and _act_timer > _act_total * 0.5 else "eat"
				"drink": want = "drink"
				"gather":
					match str(action.get("resource", "")):
						"wood": want = "gather_wood"
						"stone": want = "gather_stone"
						_: want = "gather_food"
				"inspect": want = "interact"
				"explore", "search":
					want = "idle"
					# Look around while surveying.
					if _act_timer < _act_total * 0.5:
						_facing = -absf(_facing) if fmod(_act_timer, 0.6) < 0.3 else absf(_facing)
		"resting":
			want = "rest"
		_:
			want = "idle_wood" if carrying else "idle"
	_play(want)
	_body.flip_h = _facing < 0
	_zzz.visible = state == "resting" and not inside_shelter


func _play(want: String) -> void:
	var resolved := want
	for n in ANIM_FALLBACK.get(want, [want, "idle"]):
		if _body.sprite_frames.has_animation(n):
			resolved = n
			break
	anim_name = want if resolved == want else "%s→%s" % [want, resolved]
	_body.speed_scale = 0.45 if want == "rest" and resolved != "rest" else 1.0
	if _body.animation != resolved or not _body.is_playing():
		_body.play(resolved)


# --- persistence ---------------------------------------------------------

func to_save() -> Dictionary:
	return {
		"id": agent_id, "name": display_name,
		"pos": [global_position.x, global_position.y],
		"needs": needs.snapshot(), "inventory": inventory.duplicate(),
		"known": known, "visited_regions": visited_regions,
		"seen": Marshalls.raw_to_base64(seen), "visited": Marshalls.raw_to_base64(visited),
		"journal": journal.to_save(), "goal": goal,
	}


func apply_save(d: Dictionary) -> void:
	agent_id = str(d.get("id", agent_id))
	display_name = str(d.get("name", display_name))
	journal.agent_id = agent_id
	needs.load_values(d.get("needs", {}))
	var inv: Variant = d.get("inventory", {})
	if inv is Dictionary:
		for k in inventory:
			inventory[k] = int(inv.get(k, 0))
	var k_in: Variant = d.get("known", {})
	known = k_in if k_in is Dictionary else {}
	var vr: Variant = d.get("visited_regions", {})
	visited_regions = vr if vr is Dictionary else {}
	var n := world.layout.size.x * world.layout.size.y
	for pair in [["seen", "seen"], ["visited", "visited"]]:
		var raw := Marshalls.base64_to_raw(str(d.get(pair[0], "")))
		if raw.size() == n:
			set(pair[1], raw)
	var j: Variant = d.get("journal", {})
	if j is Dictionary:
		journal.apply_save(j)
	var p: Variant = d.get("pos", null)
	if p is Array and p.size() == 2:
		var pos := Vector2(float(p[0]), float(p[1]))
		var c := world.nav.nearest_walkable(world.nav.to_cell(pos))
		# Re-validate the saved spot; never restore inside an obstacle.
		global_position = pos if world.nav.walkable(world.nav.to_cell(pos)) else (world.nav.cell_center(c) if c.x >= 0 else global_position)
	_last_tile = Vector2i(-999, -999)

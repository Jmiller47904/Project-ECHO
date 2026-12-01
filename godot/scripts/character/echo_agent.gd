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
const ACTION_TIME := {"eat": 2.2, "drink": 2.4, "gather": 2.6, "inspect": 1.8, "explore": 0.9, "rest": 6.0, "store": 2.0}
const SHELTER_REST_TIME := 8.0
const CAMPFIRE_REST_TIME := 7.0
const PATH_SPEED := 1.25     ## walking on a path is faster
const TOOL_SPEED := 0.6      ## gathering time with the right tool
const BASKET_BONUS := 3      ## extra carry capacity per item with a basket
const MAX_PATH_TILES := 16
const SETTLE_REGIONS := 3          ## projects start once this many regions are known...
const SETTLE_EXPLORED := 0.25      ## ...or this much land has been seen
const CARRY_CAP := {"berries": 3, "wood": 4, "stone": 3, "seeds": 5, "water": 0}
const CANTEEN_CAP := 3       ## drinks a canteen holds
const CANTEEN_EFFECT := 0.8  ## a carried drink relieves a little less than a pond
const THINK_TIMEOUT_MS := 4000   ## real time a decision may take before the local policy takes over
const NIGHT_SIGHT := 0.6     ## perception radius factor in the dark, away from a fire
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
var inventory := {"berries": 0, "wood": 0, "stone": 0, "seeds": 0, "water": 0}
var stage := 0              ## Progression stage reached (0 = Surviving)
var tools := {}             ## crafted tools: name -> true
var project := {}           ## active project (see _start_project)
var ideas: Array = []       ## [{bp, priority, why, data}] from dreams
var built_counts := {}      ## blueprint -> how many the agent has finished
var dreamer := Dreamer.new()
var thoughts: Array = []    ## last deliberation, for the observatory
var traits := Traits.new()  ## personality; shapes executive, planner and deliberation
var executive := Executive.new(traits)
var decision_id := ""       ## id of the decision behind the current action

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
var _route_tiles := 0.0      # length of the route walked for the current action
var _progress_at := 0.0      # sim time the active project last advanced
var _cap_hit := false
var _deposited := 0
var _last_thought := ""
var _think_started_ms := 0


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
	mind.reflected.connect(_on_reflected)
	# While a language model decides, the world stands still.
	mind.hold_world = func(on: bool): world.set_thinking(on)
	world.night_changed.connect(_on_night_changed)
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
	return {"sim_time": world.elapsed, "needs": needs.snapshot(), "x": t.x, "y": t.y, "decision": decision_id}


func remember(note: String, action_name: String = "notice", target: String = "", success: bool = true) -> void:
	remember_kind("memory", note, action_name, target, success)


## kind: "memory" (perception), "dream", "insight" or "thought". None of these
## bias preferences on either side; only "outcome" does.
func remember_kind(kind: String, note: String, action_name: String = "notice", target: String = "", success: bool = true) -> void:
	if _quiet:
		return
	journal.record(kind, action_name, target, success, note, context())
	world.log_line(("☾ " if kind == "dream" else ("✦ " if kind == "insight" else "")) + note)


func carry_cap(item: String) -> int:
	if item == "water":
		return CANTEEN_CAP if tools.has("canteen") else 0
	return int(CARRY_CAP.get(item, 99)) + (BASKET_BONUS if tools.has("basket") else 0)


## Materials the active project still has to receive in total.
func project_remaining() -> Dictionary:
	if project.is_empty():
		return {}
	var bp := Blueprints.get_bp(str(project.bp))
	if bp.get("kind", "") == "structure":
		var site := world.get_object(str(project.get("site", ""))) as ConstructionSite
		return site.remaining() if site != null else {}
	return (bp.get("cost", {}) as Dictionary).duplicate()


## Materials the active project still needs that the agent is not carrying.
func project_needs() -> Dictionary:
	var out := {}
	var rem := project_remaining()
	for k in rem:
		var n := int(rem[k]) - int(inventory.get(k, 0))
		if n > 0:
			out[k] = n
	return out


## Carried wood and stone beyond what the active project needs.
func storable() -> Dictionary:
	var out := {}
	var rem := project_remaining()
	for item in ["wood", "stone"]:
		var spare := int(inventory[item]) - int(rem.get(item, 0))
		if spare > 0:
			out[item] = spare
	return out


# --- main loop -----------------------------------------------------------

func _physics_process(delta: float) -> void:
	needs.tick(delta, state == "moving", state == "resting", world.is_night())
	_sense_timer -= delta
	if _sense_timer <= 0.0:
		_sense_timer = 0.25
		sense()
		executive.observe_weather(World.raining, 0.25)
	if state in ["moving", "acting", "resting"]:
		_check_critical_interrupt()
	match state:
		"idle":
			_decide_timer -= delta
			if _decide_timer <= 0.0:
				_decide()
		"thinking":
			# Asynchronous safety: a decision that never comes back must not freeze the body.
			if Time.get_ticks_msec() - _think_started_ms > mind.think_limit_ms():
				mind.force_local("decision timed out")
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
## the activity relieves no critical need, so a long rest or detour cannot let
## the agent dehydrate. The executive arbitrates: an action that relieves any
## critical need is never abandoned for another one (the v0.2 rule abandoned
## drinking for hunger and eating for thirst, which livelocked the agent once
## both were critical). The abandoned action is logged as "interrupted".
func _check_critical_interrupt() -> void:
	var need := executive.should_interrupt(action, needs.values, world.elapsed)
	if need == "":
		return
	_finish(false, "Abandoned %s because %s became critical" % [str(action.get("action", "")), need], "interrupted", "interrupted", {"need": need})
	_decide_timer = 0.0


# --- perception ----------------------------------------------------------

## Perceives interactables inside the perception radius. New objects become
## known only through this path, including ones placed by the observer.
func sense() -> Array:
	var visible: Array = []
	var radius := perception_tiles() * TILE
	for obj: Interactable in world.interactables():
		if obj.center().distance_to(global_position) > radius + maxf(obj.footprint.x, obj.footprint.y) * TILE * 0.5:
			continue
		var entry := obj.describe()
		visible.append(entry)
		var id: String = obj.object_id
		var mine: Dictionary = known.get(id, {})
		var prev: Dictionary = mine.duplicate() if not mine.is_empty() else {}
		if mine.is_empty():
			mine = {"visits": 0, "inspected": false, "unreachable_until": -1.0, "last_visit": -1e9}
			var where := world.layout.region_name(obj.region)
			var note := "Discovered a %s in %s" % [obj.label, where] if obj.kind != "water" else "Located a water source in %s" % where
			if not obj.built:
				remember(note, "discover", id)
				# Only finding what keeps it alive is worth dreaming about.
				if obj.kind in ["water", "berry_bush", "shelter"]:
					dreamer.note_salient(note)
		for k in entry:
			mine[k] = entry[k]
		mine["last_seen"] = world.elapsed
		known[id] = mine
		executive.on_perceive(id, mine, prev, world.elapsed)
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
	var sight := perception_tiles()
	var r := int(ceil(sight))
	for dy in range(-r, r + 1):
		for dx in range(-r, r + 1):
			var p := t + Vector2i(dx, dy)
			if L.in_bounds(p) and Vector2(dx, dy).length() <= sight:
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
	decision_id = executive.new_decision_id(agent_id)
	executive.think(self)
	offered = build_candidates()
	state = "thinking"
	_think_started_ms = Time.get_ticks_msec()
	var t := tile()
	var payload := {
		"decision_id": decision_id, "traits": traits.values.duplicate(), "executive": executive.summary(),
		"needs": needs.snapshot(), "visible": visible, "position": {"x": t.x, "y": t.y},
		"inventory": inventory.duplicate(), "goal": goal, "tools": tools.keys(),
		"project": str(project.get("bp", "")), "rates": Deliberation.DEFAULT_RATES,
		"clock": {"day": world.day_number(), "time": snappedf(world.time_of_day(), 0.001), "night": world.is_night(), "raining": World.raining},
		"stage": Progression.stage_name(stage),
		# Context for a language model: what ECHO remembers and foresees.
		"memories": journal.recent.slice(0, 12).map(func(m): return str(m.get("text", ""))),
		"forecast": {"water": Forecast.describe("water", executive.forecast.get("water", {})), "food": Forecast.describe("food", executive.forecast.get("food", {}))},
	}
	mind.request_decision(agent_id, payload, offered, needs.snapshot())


func _on_decided(c: Dictionary, why: String, source: String, p_thoughts: Array = []) -> void:
	if state != "thinking":
		return
	decision_source = source
	thoughts = p_thoughts
	if mind.last_focus != "":
		executive.set_focus(mind.last_focus, world.elapsed)
	# Keep the moments of real doubt or caution as memories, without repeats.
	for th in thoughts:
		var s := str(th)
		if (s.begins_with("Ruled out") or s.begins_with("Doubted")) and s != _last_thought:
			_last_thought = s
			remember_kind("thought", s, "reflect", str(c.get("target", "")))
			break
	start_action(c, why)


## Every candidate offered to cognition is feasible *as far as the agent
## knows*: the target is remembered, believed available and has a path.
func build_candidates() -> Array:
	var list: Array = [{"action": "rest", "target": "self", "distance": 0, "x": tile().x, "y": tile().y, "affordance": 1.0, "kind": "self"}]
	if inventory.berries > 0:
		list.append({"action": "eat", "target": "inventory", "distance": 0, "x": tile().x, "y": tile().y, "affordance": 0.75, "kind": "inventory", "resource": "food"})
	if int(inventory.water) > 0:
		list.append({"action": "drink", "target": "canteen", "distance": 0, "x": tile().x, "y": tile().y, "affordance": CANTEEN_EFFECT, "kind": "inventory", "resource": "water"})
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
		if float(belief.get("unreachable_until", -1.0)) > world.elapsed:
			continue
		var acts := _wanted_actions(belief)
		if acts.is_empty():
			continue
		# Sources that can only be inspected (a spent bush, a dry pond) have their
		# own quota. In v0.2 they shared the per-kind cap, so once the five nearest
		# bushes were dead no live bush was ever offered and eating stopped.
		var quota := kind if acts.any(func(x): return x != "inspect") else kind + ":inspect"
		if int(per_kind.get(quota, 0)) >= MAX_PER_KIND:
			continue
		var obj := world.get_object(id)
		if obj == null:
			continue
		per_kind[quota] = int(per_kind.get(quota, 0)) + 1
		var route := route_to(obj, start)
		if route.is_empty():
			belief["unreachable_until"] = world.elapsed + 45.0
			if not belief.get("noted_unreachable", false):
				belief["noted_unreachable"] = true
				remember("The %s at %d,%d looks unreachable from here" % [obj.label, belief.x, belief.y], "unreachable", id, false)
			continue
		var dist := roundi(route.length / TILE)
		var wanted := project_needs()
		for a in acts:
			var aff := 1.0
			if a == "rest" and belief.kind == "shelter":
				aff = 1.6
			elif a == "rest" and belief.kind == "campfire":
				aff = 1.3
			var c := {"action": a, "target": id, "distance": dist, "x": belief.x, "y": belief.y, "affordance": aff, "kind": belief.kind, "resource": belief.get("resource", "")}
			if a == "gather":
				var item := _gather_item(belief)
				c["resource"] = {"berries": "food"}.get(item, item)
				if wanted.has(item) or (item == "wood" and wanted.has("seeds")):
					c["plan"] = true
					c["project"] = Blueprints.display(str(project.bp))
			elif a == "build":
				c["project"] = Blueprints.display(str(project.bp))
			list.append(c)
	list.append_array(_project_candidates(start))
	# Set aside what has failed recently, before judging whether a need is unmet,
	# so that a blacklisted pond turns the thirst into a search.
	list = executive.filter_blocked(list, world.elapsed)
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
	list = executive.annotate(list, self)
	for c in list:
		_annotate(c)
	return list


## Item a gather at this belief would produce ("berries", "wood", "stone"),
## or for a store the first project-needed item it holds.
func _gather_item(belief: Dictionary) -> String:
	if belief.get("kind", "") in ["shelter", "storage"]:
		var stored: Dictionary = belief.get("stored", {})
		for k in project_needs():
			if int(stored.get(k, 0)) > 0:
				return k
		return ""
	return ITEM_FOR.get(belief.get("resource", ""), "")


## Plan / craft / build candidates for ideas and the active project.
func _project_candidates(start: Vector2i) -> Array:
	var out: Array = []
	var here := tile()
	if project.is_empty():
		# Explore before settling: no new projects until the land is somewhat known,
		# except ones the executive needs for survival (goal ideas).
		var settled := visited_regions.size() >= SETTLE_REGIONS or explored_fraction() >= SETTLE_EXPLORED
		var sorted := ideas.filter(func(i): return settled or i.get("goal", false) == true)
		sorted.sort_custom(func(a, b): return float(a.priority) > float(b.priority))
		var shown := sorted.slice(0, 2)
		for idea in sorted.slice(2):
			if idea.get("goal", false) == true:
				shown.append(idea)
		for idea in shown:
			out.append({"action": "plan", "target": "idea:" + str(idea.bp), "distance": 0, "x": here.x, "y": here.y, "affordance": 1.0,
				"kind": "idea", "priority": float(idea.priority), "project": Blueprints.display(str(idea.bp)), "why": str(idea.get("why", ""))})
		return out
	var bp := Blueprints.get_bp(str(project.bp))
	if not project_needs().is_empty():
		return out
	match str(bp.get("kind", "")):
		"tool":
			out.append({"action": "craft", "target": "project:" + str(project.bp), "distance": 0, "x": here.x, "y": here.y, "affordance": 1.0, "kind": "project", "project": bp.name})
		"path", "bridge":
			var w: Array = project.get("work", [])
			if w.size() == 2:
				var cell := world.nav.nearest_walkable(world.nav.to_cell(Vector2(Vector2i(int(w[0]), int(w[1])) * TILE) + Vector2(TILE / 2.0, TILE / 2.0)), 2)
				var cells: Array[Vector2i] = []
				if cell.x >= 0:
					cells = world.nav.cell_path(start, cell)
				if not cells.is_empty():
					out.append({"action": "build", "target": "project:" + str(project.bp), "distance": roundi(NavGrid.path_length(cells) / TILE), "x": int(w[0]), "y": int(w[1]), "affordance": 1.0, "kind": "project", "project": bp.name})
	return out


## Adds what deliberation needs to foresee an option: how long it takes,
## how it should change each need, and a readable label.
func _annotate(c: Dictionary) -> void:
	c["duration"] = snappedf(float(c.distance) / Deliberation.SPEED_TILES + _action_duration(c), 0.1)
	c["effects"] = _expected_effects(c)
	c["label"] = _label_for(c)
	if world.is_night() and str(c.action) in ["rest", "explore", "inspect"]:
		c["night"] = true
	# Personality enters deliberation through the affordance both policies honour.
	match str(c.action):
		"explore", "inspect", "search":
			c["affordance"] = snappedf(float(c.affordance) * traits.explore_affordance(), 0.01)
		"plan", "build", "craft", "tend":
			c["affordance"] = snappedf(float(c.affordance) * traits.industry_affordance(), 0.01)


func _action_duration(c: Dictionary) -> float:
	var a := str(c.action)
	match a:
		"rest":
			match str(c.get("kind", "")):
				"shelter": return SHELTER_REST_TIME
				"campfire": return CAMPFIRE_REST_TIME
			return ACTION_TIME.rest
		"gather":
			var r := str(c.get("resource", ""))
			if (r == "wood" and tools.has("axe")) or (r == "stone" and tools.has("pickaxe")):
				return ACTION_TIME.gather * TOOL_SPEED
			return ACTION_TIME.gather
		"build": return Blueprints.BUILD_TIME
		"craft": return Blueprints.CRAFT_TIME
		"plan": return Blueprints.PLAN_TIME
		"tend": return 2.5
		"fill": return 2.0
		"search": return ACTION_TIME.explore
	return float(ACTION_TIME.get(a, 2.0))


func _expected_effects(c: Dictionary) -> Dictionary:
	match str(c.action):
		"eat": return {"hunger": -45.0 * (0.75 if c.target == "inventory" else 1.0)}
		"drink": return {"thirst": -60.0 * (CANTEEN_EFFECT if c.target == "canteen" else 1.0)}
		"rest":
			var mult := {"shelter": Shelter.REST_MULTIPLIER, "campfire": Campfire.REST_MULTIPLIER}.get(str(c.get("kind", "")), 1.0) as float
			return {"energy": 36.0 * mult}
		"explore", "search": return {"curiosity": -18.0}
		"inspect": return {"curiosity": -12.0}
		"gather": return {"curiosity": -4.0}
		"store": return {"curiosity": -6.0}
		"plan": return {"curiosity": -6.0, "ambition": -6.0}
		"build": return {"curiosity": -6.0, "ambition": -8.0}
		"craft": return {"curiosity": -6.0, "ambition": -20.0}
		"tend": return {"ambition": -8.0}
	return {}


func _label_for(c: Dictionary) -> String:
	var t := str(c.target)
	var obj := world.get_object(t)
	var where := " (%d,%d)" % [int(c.get("x", 0)), int(c.get("y", 0))]
	var noun := ("the " + obj.label + where) if obj != null else t
	var suffix := (" for the " + str(c.project)) if c.get("plan", false) == true else ""
	match str(c.action):
		"eat": return "eat carried berries" if t == "inventory" else "eat at " + noun
		"drink": return "drink from the canteen" if t == "canteen" else "drink at " + noun
		"fill": return "fill the canteen at " + noun
		"rest":
			if t == "self" or obj == null:
				return "rest here"
			return ("rest in the " if c.get("kind") == "shelter" else "rest by the ") + obj.label
		"gather":
			if c.get("kind", "") in ["shelter", "storage"]:
				return "take %s from %s%s" % [c.resource, noun, suffix]
			return "gather %s from %s%s" % [{"food": "berries"}.get(c.resource, c.resource), noun, suffix]
		"inspect": return "inspect " + noun
		"explore": return "explore toward " + t
		"search": return "search for %s near %s" % ["water" if c.get("need") == "thirst" else "food", t]
		"plan":
			var bp := t.trim_prefix("idea:")
			return "plan %s (%s)" % [_verb_for(bp), str(c.get("why", ""))]
		"build":
			if obj != null:
				return "build the " + Blueprints.display(str(obj.get("blueprint")))
			return "lay a path" if t == "project:path" else "build a bridge across the pond"
		"craft": return "craft " + Blueprints.article(t.trim_prefix("project:"))
		"tend": return "tend " + noun
		"store": return "store spare materials in " + noun
	return "%s %s" % [c.action, t]


static func _verb_for(bp: String) -> String:
	match str(Blueprints.get_bp(bp).get("kind", "")):
		"tool": return "to craft " + Blueprints.article(bp)
		"path": return "to lay a path"
		"bridge": return "to bridge the pond"
	return "to build " + Blueprints.article(bp)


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
	var kind := str(belief.get("kind", ""))
	for a in belief.get("actions", []):
		match a:
			"eat":
				if avail: out.append(a)
			"drink":
				# Water is finite: a pond believed dry is not offered.
				if avail: out.append(a)
			"fill":
				if avail and int(inventory.water) < carry_cap("water"): out.append(a)
			"rest":
				out.append(a)
			"gather":
				var item := _gather_item(belief)
				if item == "" or inventory[item] >= carry_cap(item):
					continue
				# Stores are only drawn on for the active project.
				if avail or kind in ["shelter", "storage"]:
					out.append(a)
			"store":
				var spare := storable()
				if not spare.is_empty() and spare.keys().any(func(k): return inventory[k] >= carry_cap(k)):
					out.append(a)
			"build":
				if kind == "site" and str(belief.get("id", "")) == str(project.get("site", "")):
					var rem: Dictionary = belief.get("remaining", {})
					if rem.is_empty() or rem.keys().any(func(k): return int(inventory.get(k, 0)) > 0):
						out.append(a)
			"tend":
				if belief.get("needs_tending", false):
					out.append(a)
			"inspect":
				if not belief.get("inspected", false):
					out.append(a)
	return out


## How far the agent can see right now: less in the dark, unless a campfire
## is close by.
func perception_tiles() -> float:
	if world == null or not world.is_night():
		return PERCEPTION_TILES
	for obj in world.interactables():
		if obj is Campfire and obj.center().distance_to(global_position) <= Campfire.LIGHT_RADIUS_TILES * TILE:
			return PERCEPTION_TILES
	return PERCEPTION_TILES * NIGHT_SIGHT


func _on_night_changed(night: bool) -> void:
	if night:
		remember("Night fell over the woodland; I can see less far", "nightfall", "world")
	else:
		remember("Morning came: day %d" % world.day_number(), "dawn", "world")


## Known wild sources that are spent for good, per kind.
func exhausted_counts() -> Dictionary:
	var out := {}
	for id in known:
		var b: Dictionary = known[id]
		if b.get("exhausted", false):
			var k := str(b.get("kind", ""))
			out[k] = int(out.get(k, 0)) + 1
	return out


## Reaching a new stage of life is an achievement in itself.
func _check_stage() -> void:
	var s := Progression.stage_index(built_counts, tools)
	if s <= stage:
		return
	stage = s
	needs.satisfy("achieve")
	var st: Dictionary = Progression.STAGES[s]
	var prev: String = Progression.stage_name(s - 1)
	remember_kind("insight", "My life has moved on from %s to %s: I can now %s" % [prev.to_lower(), str(st.name).to_lower(), st.goal], "stage", st.id)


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
	var wanted := traits.frontier_count()
	for e in scored:
		if out.size() >= wanted:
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
	action["decision"] = decision_id
	reason = why
	goal = LocalPolicy.goal_for(c)
	_target = null
	_repaths = 0
	destination = Vector2.INF
	action_started.emit(self, action)
	var target: String = c.target
	_route_tiles = 0.0
	if target == "self":
		_begin_timed("resting", ACTION_TIME.rest)
		return
	if target == "inventory":
		_begin_timed("acting", ACTION_TIME.eat)
		return
	if target == "canteen":
		_begin_timed("acting", ACTION_TIME.drink)
		return
	if target.begins_with("idea:"):
		_begin_timed("acting", Blueprints.PLAN_TIME)
		return
	if c.action == "craft":
		_begin_timed("acting", Blueprints.CRAFT_TIME)
		return
	var start := nav_cell()
	if target.begins_with("project:"):
		var w: Array = project.get("work", [])
		if w.size() != 2:
			_finish(false, "Lost track of where to work on the %s" % Blueprints.display(target.trim_prefix("project:")), "outcome", "precondition")
			return
		_dest_cell = world.nav.nearest_walkable(world.nav.to_cell(Vector2(Vector2i(int(w[0]), int(w[1])) * TILE) + Vector2(TILE / 2.0, TILE / 2.0)), 2)
		var pcells: Array[Vector2i] = []
		if _dest_cell.x >= 0:
			pcells = world.nav.cell_path(start, _dest_cell)
		if pcells.is_empty():
			_finish(false, "Could not reach the place to build the %s" % Blueprints.display(target.trim_prefix("project:")), "outcome", "unreachable")
			return
		_route_tiles = NavGrid.path_length(pcells) / TILE
		_set_path(pcells)
		return
	if c.action == "explore" or c.action == "search":
		var parts := target.split(",")
		var t := Vector2i(int(parts[0]), int(parts[1]))
		_dest_cell = world.nav.nearest_walkable(world.nav.to_cell(Vector2(t * TILE) + Vector2(TILE / 2.0, TILE / 2.0)), 1)
		var cells: Array[Vector2i] = []
		if _dest_cell.x >= 0:
			cells = world.nav.cell_path(start, _dest_cell)
		if cells.is_empty():
			_finish(false, "Could not find a way to the unexplored spot at %s" % target, "outcome", "unreachable")
			return
		_set_path(cells)
		return
	var obj := world.get_object(target)
	if obj == null:
		known.erase(target)
		_finish(false, "Went looking for a remembered place that no longer exists", "outcome", "vanished")
		return
	_target = obj
	var route := route_to(obj, start)
	if route.is_empty():
		_mark_unreachable(target)
		_finish(false, "Attempted to reach an inaccessible %s" % obj.label, "outcome", "unreachable")
		return
	var cells: Array[Vector2i] = route.cells
	_dest_cell = cells[cells.size() - 1]
	_route_tiles = route.length / TILE
	_check_detour(tile(), obj.center_tile(), _route_tiles)
	_set_path(cells)


## When the route is much longer than the straight line because a pond is in
## the way, remember the crossing: repeated detours become a bridge idea.
func _check_detour(from: Vector2i, to: Vector2i, route_tiles: float) -> void:
	var straight := Vector2(from).distance_to(Vector2(to))
	if straight < 4.0 or route_tiles < straight * 1.5:
		return
	for p in world.layout.ponds:
		var r: Rect2i = p.rect
		var hits: Array[Vector2i] = []
		var steps := int(straight * 4.0)
		for i in steps + 1:
			var q := Vector2(from).lerp(Vector2(to), float(i) / steps) + Vector2(0.5, 0.5)
			var t := Vector2i(floori(q.x), floori(q.y))
			if r.has_point(t) and not hits.has(t):
				hits.append(t)
		if hits.is_empty():
			continue
		var water := world.get_object(str(p.id)) as WaterSource
		if water == null:
			return
		var horizontal := absi(to.x - from.x) >= absi(to.y - from.y)
		var mid: Vector2i = hits[hits.size() / 2]
		var tiles: Array = []
		if horizontal:
			for x in range(r.position.x, r.end.x):
				tiles.append([x, mid.y])
		else:
			for y in range(r.position.y, r.end.y):
				tiles.append([mid.x, y])
		if tiles.size() <= 5 and not water.bridged.has(mid):
			dreamer.note_detour(str(p.id), tiles)
		return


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
	var spd := SPEED * (PATH_SPEED if world.layout.is_path(tile()) else 1.0) * needs.vitality()
	velocity = to.limit_length(spd * delta) / maxf(delta, 0.0001)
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
		_finish(false, "Got stuck trying to reach a %s and gave up (%s)" % [what, why], "outcome", "stuck")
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
		_finish(false, "Attempted to reach an inaccessible %s" % (_target.label if _target != null else "spot"), "outcome", "unreachable")
		return
	_set_path(cells)


func _mark_unreachable(id: String) -> void:
	if known.has(id):
		known[id]["unreachable_until"] = world.elapsed + 45.0


func _arrive() -> void:
	if action.action == "explore" or action.action == "search":
		_begin_timed("acting", ACTION_TIME.explore)
		return
	if str(action.target).begins_with("project:"):
		_begin_timed("acting", Blueprints.BUILD_TIME)
		return
	if _target == null or not is_instance_valid(_target):
		_finish(false, "The target vanished before I arrived", "outcome", "vanished")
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
		_finish(false, "Found the %s unable to provide %s (depleted)" % [_target.label, action.action], "outcome", "depleted")
		return
	if action.action == "rest":
		if _target is Shelter:
			inside_shelter = true
			_body.visible = false
			_begin_timed("resting", SHELTER_REST_TIME)
		else:
			_begin_timed("resting", CAMPFIRE_REST_TIME)
		return
	_begin_timed("acting", _action_duration(action))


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
			_finish(false, "Reached for berries but had none", "outcome", "precondition")
		return
	if target == "canteen":
		if int(inventory.water) > 0:
			inventory.water -= 1
			needs.satisfy("drink", CANTEEN_EFFECT)
			_finish(true, "Drank from the canteen (%d left)" % inventory.water)
		else:
			_finish(false, "Lifted the canteen but it was empty", "outcome", "precondition")
		return
	if a == "explore" or a == "search":
		needs.satisfy("explore")
		if a == "search":
			_finish(true, "Searched for %s around %s" % ["water" if action.get("need") == "thirst" else "food", target])
		else:
			_finish(true, "Surveyed the area around %s" % target)
		return
	if target.begins_with("idea:"):
		var r := _start_project(target.trim_prefix("idea:"))
		if r.ok:
			needs.satisfy("plan")
		_finish(r.ok, r.note, "outcome", "" if r.ok else "precondition")
		return
	if target.begins_with("project:"):
		var r2 := _work_direct_project()
		if r2.ok:
			needs.satisfy("build")
		_finish(r2.ok, r2.note, "outcome", "" if r2.ok else "no_materials")
		return
	if _target == null or not is_instance_valid(_target):
		_finish(false, "The target vanished", "outcome", "vanished")
		return
	var stored_before := 0
	for k in ["wood", "stone"]:
		stored_before += int(inventory[k])
	var result: Dictionary = _target.perform(a, self)
	var ok: bool = result.get("success", false)
	_cap_hit = false
	_deposited = 0
	if ok:
		var effect: float = result.get("effect", 1.0)
		match a:
			"eat", "drink", "rest", "inspect":
				needs.satisfy(a, effect)
			"fill":
				var w := int((result.get("yield", {}) as Dictionary).get("water", 0))
				inventory.water = mini(carry_cap("water"), int(inventory.water) + w)
			"gather":
				needs.satisfy("gather")
				var y: Dictionary = result.get("yield", {})
				var from_nature := not (_target is Shelter or _target is StorageCache)
				for item in y:
					var n := int(y[item])
					if from_nature and ((item == "wood" and tools.has("axe")) or (item == "stone" and tools.has("pickaxe"))):
						n *= 2
					inventory[item] = mini(carry_cap(item), int(inventory.get(item, 0)) + n)
					_cap_hit = _cap_hit or inventory[item] >= carry_cap(item)
				if project_remaining().keys().any(func(k): return y.has(k)):
					_progress_at = world.elapsed
			"build", "store":
				needs.satisfy("build")
			"tend":
				needs.satisfy("tend")
				_progress_at = world.elapsed
		if a == "inspect" and known.has(target):
			known[target]["inspected"] = true
		if a == "rest" or a == "store":
			var after := 0
			for k in ["wood", "stone"]:
				after += int(inventory[k])
			_deposited = stored_before - after
		if a == "build":
			_progress_at = world.elapsed
			if known.has(target):
				known[target]["remaining"] = (_target as ConstructionSite).remaining()
			if result.get("completed", false):
				# _finish clears _target, so keep the site first.
				var site := _target as ConstructionSite
				_finish(true, str(result.get("note", "")))
				_complete_structure(site)
				return
	_finish(ok, str(result.get("note", "")), "outcome", "" if ok else str(result.get("code", "precondition")))


# --- projects ------------------------------------------------------------

## Turns an idea into the active project. Structures get a site chosen and
## placed now; paths and bridges get their tiles and a work spot.
func _start_project(bp_id: String) -> Dictionary:
	var idea: Dictionary = {}
	for i in ideas:
		if str(i.bp) == bp_id:
			idea = i
	ideas = ideas.filter(func(i): return str(i.bp) != bp_id)
	var bp := Blueprints.get_bp(bp_id)
	if bp.is_empty() or not project.is_empty():
		return {"ok": false, "note": "Could not plan %s" % Blueprints.article(bp_id)}
	var data: Dictionary = idea.get("data", {})
	var p := {"bp": bp_id, "started": world.elapsed, "why": str(idea.get("why", ""))}
	var where := ""
	match str(bp.kind):
		"structure":
			var origin := _choose_site(bp_id, data)
			var site: ConstructionSite = world.start_site(bp_id, origin) if origin.x >= 0 else null
			if site == null:
				return {"ok": false, "note": "Could not find a good spot for %s" % Blueprints.article(bp_id)}
			_learn(site)
			p["site"] = site.object_id
			where = " at %d,%d" % [origin.x, origin.y]
		"path":
			var tiles := _path_tiles(str(data.get("target", "")))
			if tiles.size() < 3:
				return {"ok": false, "note": "There was no room for a path there"}
			p["tiles"] = tiles
			p["work"] = tiles[0]
			p["target"] = str(data.get("target", ""))
		"bridge":
			var water := world.get_object(str(data.get("pond", ""))) as WaterSource
			var tiles: Array = data.get("tiles", [])
			var vt: Array = tiles.map(func(t): return Vector2i(int(t[0]), int(t[1])))
			if water == null or not water.can_bridge(vt):
				return {"ok": false, "note": "The pond could not be bridged there"}
			var first: Vector2i = vt[0]
			var step := Vector2i(-1, 0) if vt.size() < 2 or vt[0].y == vt[1].y else Vector2i(0, -1)
			var work := first + step
			if not world.layout.is_land(work):
				return {"ok": false, "note": "There was no firm ground to start a bridge from"}
			p["pond"] = water.object_id
			p["tiles"] = tiles
			p["work"] = [work.x, work.y]
	project = p
	_progress_at = world.elapsed
	var need := Blueprints.cost_text(bp.cost)
	return {"ok": true, "note": "Decided %s%s (%s); it will take %s" % [_verb_for(bp_id), where, p.why, need]}


## Crafting a tool, laying a path or building a bridge: all materials are
## carried, consumed here, and the change happens at once.
func _work_direct_project() -> Dictionary:
	if project.is_empty():
		return {"ok": false, "note": "Had nothing to work on"}
	var bp_id := str(project.bp)
	var bp := Blueprints.get_bp(bp_id)
	if not project_needs().is_empty():
		return {"ok": false, "note": "Still need %s for the %s" % [Blueprints.cost_text(project_needs()), bp.name]}
	var note := ""
	match str(bp.kind):
		"tool":
			tools[bp_id] = true
			note = "Crafted %s" % Blueprints.article(bp_id)
		"path":
			var n := world.lay_path(project.get("tiles", []))
			if n == 0:
				_abandon_project("The path I planned was no longer needed")
				return {"ok": false, "note": "Could not lay the path"}
			var obj := world.get_object(str(project.get("target", "")))
			note = "Laid a path of %d tiles toward the %s" % [n, obj.label if obj != null else "place I visit most"]
		"bridge":
			if not world.build_bridge(str(project.get("pond", "")), project.get("tiles", [])):
				_abandon_project("The bridge could not be built")
				return {"ok": false, "note": "Could not build the bridge"}
			note = "Built a bridge across the pond"
	for k in bp.cost:
		inventory[k] = int(inventory[k]) - int(bp.cost[k])
	built_counts[bp_id] = int(built_counts.get(bp_id, 0)) + 1
	project = {}
	executive.note_project_done(self, bp_id)
	dreamer.note_salient(note)
	needs.satisfy("achieve")
	call_deferred("_check_stage")
	return {"ok": true, "note": note}


func _complete_structure(site: ConstructionSite) -> void:
	var bp_id := site.blueprint
	var obj := world.finish_construction(site)
	known.erase(site.object_id)
	if obj != null:
		_learn(obj)
	built_counts[bp_id] = int(built_counts.get(bp_id, 0)) + 1
	project = {}
	executive.note_project_done(self, bp_id)
	needs.satisfy("achieve")
	call_deferred("_check_stage")
	var note := ("Planted %s" if bp_id in ["sapling", "berry_patch"] else "Finished building %s") % Blueprints.article(bp_id)
	dreamer.note_salient(note)
	remember_kind("insight", "%s — the first thing I have made with my own hands" % note if built_counts.size() == 1 and built_counts[bp_id] == 1 else note, "built", obj.object_id if obj != null else "")


func _abandon_project(why: String) -> void:
	if project.is_empty():
		return
	var site := world.get_object(str(project.get("site", ""))) as ConstructionSite
	if site != null:
		known.erase(site.object_id)
		world.remove_object(site)
	project = {}
	remember_kind("insight", why, "abandon", "self", false)


## Knows an object immediately (the agent made it), without waiting for perception.
func _learn(obj: Interactable) -> void:
	var mine: Dictionary = known.get(obj.object_id, {"visits": 0, "inspected": true, "unreachable_until": -1.0, "last_visit": -1e9})
	var d := obj.describe()
	for k in d:
		mine[k] = d[k]
	mine["last_seen"] = world.elapsed
	known[obj.object_id] = mine


## Door tile of home: a house the agent built, else a known shelter, else spawn.
func home_tile() -> Vector2i:
	var best: Interactable = null
	for id in known:
		if str(known[id].get("kind", "")) == "shelter":
			var o := world.get_object(id)
			if o != null and (best == null or (o.built and not best.built)):
				best = o
	if best == null:
		return world.layout.spawn_tile
	return Vector2i(best.tile_origin.x, best.tile_origin.y + best.footprint.y)


## Nearest valid, reachable building spot around home (or the pond named in
## `data`), preferring a comfortable distance rather than right at the door.
func _choose_site(bp_id: String, data: Dictionary) -> Vector2i:
	var bp := Blueprints.get_bp(bp_id)
	var s: Array = bp.get("size", [1, 1])
	var size := Vector2i(int(s[0]), int(s[1]))
	var center := home_tile()
	var min_r := 2
	if str(bp.get("near", "")) == "water":
		var pond := world.get_object(str(data.get("pond", "")))
		if pond != null:
			center = pond.center_tile()
			min_r = maxi(pond.footprint.x, pond.footprint.y) / 2 + 2
	var start := nav_cell()
	for r in range(min_r, min_r + 6):
		var ring: Array[Vector2i] = []
		for y in range(center.y - r, center.y + r + 1):
			for x in range(center.x - r, center.x + r + 1):
				if maxi(absi(x - center.x), absi(y - center.y)) == r:
					ring.append(Vector2i(x, y))
		# Closest first; ties broken by row then column so the choice is deterministic.
		ring.sort_custom(func(a, b): return _site_key(a, center) < _site_key(b, center))
		for t in ring:
			if not world.can_build(size, t).ok:
				continue
			var door := world.nav.nearest_walkable(world.nav.to_cell(Vector2(Vector2i(t.x, t.y + size.y) * TILE) + Vector2(TILE / 2.0, TILE / 2.0)), 1)
			if door.x >= 0 and not world.nav.cell_path(start, door).is_empty():
				return t
	return Vector2i(-1, -1)


static func _site_key(t: Vector2i, center: Vector2i) -> float:
	return Vector2(t - center).length_squared() * 1e6 + t.y * 1e3 + t.x


## Tiles from home toward `target_id` along the walking route, for a path.
func _path_tiles(target_id: String) -> Array:
	var obj := world.get_object(target_id)
	if obj == null:
		return []
	var home := world.nav.nearest_walkable(world.nav.to_cell(Vector2(home_tile() * TILE) + Vector2(TILE / 2.0, TILE / 2.0)), 2)
	if home.x < 0:
		return []
	var route := route_to(obj, home)
	if route.is_empty():
		return []
	var out: Array = []
	var seen_t := {}
	for c in route.cells:
		var t := Vector2i(floori(c.x * NavGrid.CELL / float(TILE)), floori(c.y * NavGrid.CELL / float(TILE)))
		if seen_t.has(t):
			continue
		seen_t[t] = true
		if world.layout.is_land(t) and not world.layout.is_path(t):
			out.append([t.x, t.y])
		if out.size() >= MAX_PATH_TILES:
			break
	return out


func _maybe_dream(deep: bool) -> void:
	if not dreamer.should_dream(world.elapsed, deep):
		return
	var r := dreamer.dream({"elapsed": world.elapsed, "tools": tools, "built": built_counts,
		"ideas": ideas.map(func(i): return str(i.bp)), "project": project, "project_progress_at": _progress_at,
		"ambition": float(needs.values.ambition), "next": Progression.next_missing(built_counts, tools),
		"next_stage": Progression.stage_name(stage + 1), "exhausted": exhausted_counts(), "seeds": int(inventory.seeds)})
	if not str(r.text).begins_with("Slept"):
		remember_kind("dream", r.text, "dream", "self")
	for i in r.insights:
		remember_kind("insight", i, "insight", "self")
	for idea in r.ideas:
		ideas.append(idea)
		remember_kind("insight", "Had an idea: %s, because %s" % [_verb_for(str(idea.bp)).trim_prefix("to "), idea.why], "idea", "idea:" + str(idea.bp))
	if r.abandon != "":
		_abandon_project(r.abandon)
	# A language model, if the service has one, reflects on the same experience.
	var bps: Array = Blueprints.ALL.keys().filter(func(b): return Blueprints.get_bp(b).get("kind", "") != "tool" or not tools.has(b))
	mind.request_reflection(agent_id, {"memories": journal.recent.slice(0, 30).map(func(m): return str(m.get("text", ""))),
		"needs": needs.snapshot(), "inventory": inventory.duplicate(), "tools": tools.keys(), "built": built_counts.duplicate(),
		"stage": Progression.stage_name(stage), "ideas": ideas.map(func(i): return str(i.bp)), "project": str(project.get("bp", "")),
		"forecast": {"water": Forecast.describe("water", executive.forecast.get("water", {})), "food": Forecast.describe("food", executive.forecast.get("food", {}))},
		"blueprints": bps})


## The language model's reflection: its dream and insights become memories;
## its project ideas are accepted only for known blueprints that are not
## already held, under way, or (for tools) already owned.
func _on_reflected(r: Dictionary) -> void:
	var dream := str(r.get("dream", "")).substr(0, 300)
	if dream != "":
		remember_kind("dream", dream, "dream", "self")
	var insights: Variant = r.get("insights", [])
	if insights is Array:
		for t in (insights as Array).slice(0, 3):
			if t is String and t != "":
				remember_kind("insight", (t as String).substr(0, 200), "insight", "self")
	var proposed: Variant = r.get("ideas", [])
	if not proposed is Array:
		return
	for i in (proposed as Array).slice(0, 2):
		if not i is Dictionary:
			continue
		var bp := str(i.get("bp", ""))
		var known_bp := Blueprints.get_bp(bp)
		if known_bp.is_empty() or ideas.any(func(x): return str(x.bp) == bp) or str(project.get("bp", "")) == bp:
			continue
		if str(known_bp.kind) == "tool" and tools.has(bp):
			continue
		if bp in ["path", "bridge"]:
			continue   # these need a concrete place, which only the Dreamer supplies
		var why := str(i.get("why", "it came to me in a dream")).substr(0, 120)
		ideas.append({"bp": bp, "priority": clampf(float(i.get("priority", 10.0)), 0.0, 30.0), "why": why, "source": "llm"})
		remember_kind("insight", "Had an idea: %s, because %s" % [_verb_for(bp).trim_prefix("to "), why], "idea", "idea:" + bp)


## kind "interrupted" is logged but excluded from experience-based preference.
## code classifies a failure for the executive: depleted, unreachable, stuck,
## vanished, precondition, no_materials, interrupted (default "failed").
func _finish(success: bool, note: String, kind: String = "outcome", code: String = "", extra: Dictionary = {}) -> void:
	var a := str(action.get("action", "none"))
	var target := str(action.get("target", ""))
	if code == "":
		code = "ok" if success else "failed"
	var ctx := context()
	ctx["decision"] = str(action.get("decision", decision_id))
	var ev := journal.record(kind, a, target, success, note if note != "" else ("Completed " if success else "Failed ") + a, ctx)
	ev["code"] = code
	if success and a in ["drink", "eat"]:
		executive.note_consumption("water" if a == "drink" else "food", world.elapsed)
	executive.on_outcome(self, {"decision": ctx.decision, "action": a, "target": target, "success": success, "code": code, "note": note,
		"label": str(action.get("label", "")), "step": str(action.get("step", "")), "goal_need": str(action.get("goal_need", "")),
		"need": str(extra.get("need", "")), "tile": tile(), "route": _route_tiles, "kind": str(action.get("kind", "")),
		"resource": str(action.get("resource", ""))})
	world.log_line(("✓ " if success else "✗ ") + note)
	if kind == "outcome":
		dreamer.note_outcome({"action": a, "target": target, "success": success, "label": str(action.get("label", "")),
			"kind": str(action.get("kind", "")), "resource": str(action.get("resource", "")), "distance": _route_tiles,
			"cap_hit": _cap_hit, "deposited": _deposited})
		if not success:
			dreamer.note_salient(note)
	_cap_hit = false
	_deposited = 0
	action_finished.emit(self, a, success, note)
	var was_inside := inside_shelter
	if a == "rest" and success and kind == "outcome":
		# Dreaming happens at the end of a rest; deeper sleep under a roof.
		call_deferred("_maybe_dream", was_inside or world.is_night())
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


## Shelter/storage hook: hands over materials (not food) that the active
## project does not need.
func take_storable() -> Dictionary:
	var out := storable()
	for item in out:
		inventory[item] = int(inventory[item]) - int(out[item])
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
					if action.get("kind", "") in ["shelter", "storage"]:
						want = "interact"
					else:
						match str(action.get("resource", "")):
							"wood": want = "gather_wood"
							"stone": want = "gather_stone"
							_: want = "gather_food"
				"inspect", "build", "craft", "store", "tend": want = "interact"
				"plan": want = "idle"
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
		"tools": tools.keys(), "project": project, "ideas": ideas, "built_counts": built_counts,
		"dreamer": dreamer.to_save(), "progress_at": _progress_at, "stage": stage,
		"traits": traits.to_save(), "executive": executive.to_save(),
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
	tools = {}
	var tl: Variant = d.get("tools", [])
	if tl is Array:
		for t in tl:
			if Blueprints.get_bp(str(t)).get("kind", "") == "tool":
				tools[str(t)] = true
	var pj: Variant = d.get("project", {})
	project = pj if pj is Dictionary and Blueprints.get_bp(str(pj.get("bp", ""))).size() > 0 else {}
	var idl: Variant = d.get("ideas", [])
	ideas = (idl as Array).filter(func(i): return i is Dictionary and Blueprints.get_bp(str(i.get("bp", ""))).size() > 0) if idl is Array else []
	var bc: Variant = d.get("built_counts", {})
	built_counts = bc if bc is Dictionary else {}
	dreamer.apply_save(d.get("dreamer", {}))
	traits.apply_save(d.get("traits", {}))
	executive.apply_save(d.get("executive", {}))
	_progress_at = float(d.get("progress_at", 0.0))
	stage = clampi(int(d.get("stage", 0)), 0, Progression.STAGES.size() - 1)
	var p: Variant = d.get("pos", null)
	if p is Array and p.size() == 2:
		var pos := Vector2(float(p[0]), float(p[1]))
		var c := world.nav.nearest_walkable(world.nav.to_cell(pos))
		# Re-validate the saved spot; never restore inside an obstacle.
		global_position = pos if world.nav.walkable(world.nav.to_cell(pos)) else (world.nav.cell_center(c) if c.x >= 0 else global_position)
	_last_tile = Vector2i(-999, -999)

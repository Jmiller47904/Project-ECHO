extends Node
## Headless scenario tests for the Godot simulation.
##
##   godot --headless --path godot --fixed-fps 60 res://tests/test_runner.tscn -- --offline --fresh --no-autosave [--survival-minutes=N] [--online]
##
## Each test instantiates the real world scene. Results are printed as
## "PASS"/"FAIL" lines plus a JSON summary; the exit code is the failure count.

const WORLD := preload("res://scenes/world/world.tscn")

## Fewer recorded checks than this means a test section crashed part-way.
const EXPECTED_MIN_CHECKS := 100

var results: Array = []
var survival_minutes := 20.0
var online := false


func _ready() -> void:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--survival-minutes="):
			survival_minutes = float(a.split("=")[1])
		elif a == "--online":
			online = true
	await _run()


func check(name: String, ok: bool, detail: String = "") -> void:
	results.append({"name": name, "ok": ok, "detail": detail})
	print(("PASS  " if ok else "FAIL  ") + name + ("  — " + detail if detail != "" else ""))


func _spawn_world() -> World:
	var w := WORLD.instantiate() as World
	if w == null:
		check("world scene instantiates", false, "WORLD.instantiate() returned null (script error?)")
		return null
	add_child(w)
	await get_tree().physics_frame
	return w


func _free_world(w: World) -> void:
	w.queue_free()
	Engine.time_scale = 1.0
	await get_tree().process_frame


func _run() -> void:
	await test_layout()
	await test_objects_and_metadata()
	await test_depletion_and_regrowth()
	await test_placement_and_perception()
	await test_policy_validation()
	await test_save_round_trip()
	test_deliberation()
	test_dreaming()
	await test_construction()
	await test_tools_and_storage()
	await test_paths_and_bridges()
	await test_day_and_night()
	await test_finite_and_renewable()
	test_progress()
	await test_survival()
	if results.size() < EXPECTED_MIN_CHECKS:
		check("all test sections ran", false, "only %d checks recorded; a test crashed" % results.size())
	var failed := results.filter(func(r): return not r.ok).size()
	print("SUMMARY ", JSON.stringify({"total": results.size(), "failed": failed}))
	get_tree().quit(failed)


func test_layout() -> void:
	var a := WorldLayout.generate(2026)
	var b := WorldLayout.generate(2026)
	var same := a.objects.size() == b.objects.size()
	for i in mini(a.objects.size(), b.objects.size()):
		same = same and a.objects[i].id == b.objects[i].id and a.objects[i].tile == b.objects[i].tile
	check("layout is deterministic for a seed", same, "%d objects" % a.objects.size())
	var ids := {}
	for o in a.objects:
		ids[o.id] = true
	check("object ids are unique", ids.size() == a.objects.size())
	var kinds := {}
	for o in a.objects:
		kinds[o.type] = int(kinds.get(o.type, 0)) + 1
	check("habitat contains trees, bushes, rocks, shelter", kinds.get("tree", 0) > 40 and kinds.get("berry_bush", 0) > 10 and kinds.get("rock", 0) > 10 and kinds.get("shelter", 0) == 1, str(kinds))
	check("habitat has ponds, paths and flowers", a.ponds.size() >= 3 and a.path.count(1) > 40 and a.decor.size() > 100, "%d ponds, %d path tiles, %d decor" % [a.ponds.size(), a.path.count(1), a.decor.size()])


func test_objects_and_metadata() -> void:
	var w := await _spawn_world()
	var agent := w.primary_agent()
	var start := agent.nav_cell()
	var reachable := 0
	var required := ["id", "kind", "resource", "x", "y", "available", "quantity", "capacity", "actions"]
	var meta_ok := true
	for obj in w.interactables():
		var d := obj.describe()
		for k in required:
			meta_ok = meta_ok and d.has(k)
		if not agent.route_to(obj, start).is_empty():
			reachable += 1
	check("all interactables expose the metadata contract", meta_ok)
	var frac := float(reachable) / w.interactables().size()
	check("most interactables are reachable from spawn", frac > 0.9, "%.1f%% (%d/%d)" % [frac * 100, reachable, w.interactables().size()])
	var ponds := w.interactables().filter(func(o): return o.kind == "water")
	var shore_ok := true
	for p in ponds:
		for c in w.nav.cells_in_rect(p.blocked_rect()):
			shore_ok = shore_ok and not w.nav.walkable(c)
		shore_ok = shore_ok and not p.interaction_cells(w.nav).is_empty()
	check("ponds are solid deep water with walkable shore cells", shore_ok, "%d ponds" % ponds.size())
	await _free_world(w)


func test_depletion_and_regrowth() -> void:
	var w := await _spawn_world()
	var bush: BerryBush = w.interactables().filter(func(o): return o is BerryBush)[0]
	for i in 3:
		bush.perform("eat", null)
	check("berry bush depletes after its capacity is consumed", not bush.available() and bush.is_depleted(), "quantity %.2f" % bush.quantity)
	check("depleted bush refuses eating", not bush.perform("eat", null).success)
	check("depleted bush changes appearance", bush.get_node("Sprite").modulate != Color.WHITE)
	bush.simulate(31.0)
	check("berries regrow (~1 per 30 s)", bush.available(), "quantity %.2f" % bush.quantity)
	var tree: TreeResource = w.interactables().filter(func(o): return o is TreeResource)[0]
	for i in 4:
		tree.perform("gather", null)
	check("harvested tree becomes a stump but still blocks", tree.is_depleted() and not w.nav.walkable(w.nav.to_cell(tree.center())))
	await _free_world(w)


func test_placement_and_perception() -> void:
	var w := await _spawn_world()
	var agent := w.primary_agent()
	agent.set_physics_process(false)
	var water_tile := Vector2i(0, 0)
	check("cannot place a bush in open water", not w.can_place("berry_bush", water_tile).ok)
	# Find a free tile well outside perception, then one inside it.
	var far := Vector2i(-1, -1)
	var near := Vector2i(-1, -1)
	var here := agent.tile()
	for y in range(3, w.layout.size.y - 3):
		for x in range(3, w.layout.size.x - 3):
			var t := Vector2i(x, y)
			var d := Vector2(t - here).length()
			if far.x < 0 and d > 12 and w.can_place("berry_bush", t).ok:
				far = t
			if near.x < 0 and d > 2 and d < 4 and w.can_place("berry_bush", t).ok:
				near = t
	var far_obj := w.place_object("berry_bush", far)
	var near_obj := w.place_object("berry_bush", near)
	check("observer can place food sources", far_obj != null and near_obj != null)
	check("placed object is not known before perception", not agent.known.has(far_obj.object_id) and not agent.known.has(near_obj.object_id))
	agent.sense()
	check("nearby placed object is perceived normally", agent.known.has(near_obj.object_id))
	check("distant placed object stays unknown", not agent.known.has(far_obj.object_id))
	var pond_tile := Vector2i(-1, -1)
	for y in range(4, w.layout.size.y - 4):
		for x in range(4, w.layout.size.x - 4):
			if pond_tile.x < 0 and Vector2(Vector2i(x, y) - here).length() > 6 and w.can_place("water", Vector2i(x, y)).ok:
				pond_tile = Vector2i(x, y)
	var pond := w.place_object("water", pond_tile)
	check("observer can introduce a pond on valid land", pond != null and not w.nav.walkable(w.nav.to_cell(pond.center())) and not w.layout.is_land(pond_tile))
	check("pond placement over existing water is rejected", not w.can_place("water", pond_tile).ok)
	await _free_world(w)


func test_policy_validation() -> void:
	var needs := {"hunger": 80.0, "thirst": 10.0, "energy": 90.0, "curiosity": 10.0}
	var offered := [{"action": "rest", "target": "self", "distance": 0}, {"action": "eat", "target": "b1", "distance": 2}, {"action": "drink", "target": "p1", "distance": 1}]
	var pick := LocalPolicy.choose(offered, needs, {})
	check("local policy eats when hungry and drink is gated", pick.candidate.target == "b1", pick.reason)
	var j := MemoryJournal.new()
	j.record("outcome", "eat", "b1", false, "", {})
	j.record("outcome", "eat", "b1", false, "", {})
	offered.append({"action": "eat", "target": "b2", "distance": 4})
	pick = LocalPolicy.choose(offered, needs, j.history())
	check("local policy learns from failed outcomes", pick.candidate.target == "b2")
	# The client must refuse an action it never offered.
	var c := CognitionClient.new()
	c.journal = j
	add_child(c)
	var got: Array = []
	c.decided.connect(func(cand, _r, src, _t): got.append([cand.target, src]))
	c._offered = offered
	c._needs = needs
	c._request_id = "rq"
	c._sent_at = Time.get_ticks_msec()
	c._on_response(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), JSON.stringify({"request_id": "rq", "action": "teleport", "target": "b1", "ack": []}).to_utf8_buffer())
	check("unoffered Python action is rejected and falls back locally", got.size() == 1 and got[0][1] == "local")
	c._on_response(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), JSON.stringify({"request_id": "rq", "action": "eat", "target": "b2", "ack": []}).to_utf8_buffer())
	check("offered Python action is accepted", got.size() == 2 and got[1] == ["b2", "python"])
	c._on_response(HTTPRequest.RESULT_SUCCESS, 200, PackedStringArray(), JSON.stringify({"request_id": "other", "action": "eat", "target": "b2", "ack": []}).to_utf8_buffer())
	check("response with wrong request id is rejected", got.size() == 3 and got[2][1] == "local")
	c.queue_free()


func test_save_round_trip() -> void:
	var w := await _spawn_world()
	var agent := w.primary_agent()
	w.set_speed(8.0)
	for i in 600:
		await get_tree().physics_frame
	var placed := w.place_object("rock", _free_tile(w, agent.tile(), 8))
	var bush: BerryBush = w.interactables().filter(func(o): return o is BerryBush)[1]
	bush.perform("eat", null)
	var data := SaveManager.capture(w)
	var path := "user://test_roundtrip.json"
	check("world save writes atomically", SaveManager.write(path, data))
	var snapshot := {"needs": agent.needs.snapshot(), "known": agent.known.size(), "pos": agent.global_position, "outbox": agent.journal.outbox.size(), "bush": bush.quantity, "elapsed": w.elapsed, "regions": agent.visited_regions.size(), "bush_id": bush.object_id, "placed_id": placed.object_id}
	await _free_world(w)
	var w2 := await _spawn_world()
	SaveManager.apply(w2, SaveManager.read(path))
	var a2 := w2.primary_agent()
	var needs_ok := true
	for k in Needs.KEYS:
		needs_ok = needs_ok and absf(float(a2.needs.values[k]) - float(snapshot.needs[k])) < 0.01
	check("needs persist", needs_ok)
	check("spatial memory persists", a2.known.size() == snapshot.known and a2.visited_regions.size() == snapshot.regions, "%d known" % a2.known.size())
	check("position persists", a2.global_position.distance_to(snapshot.pos) < 1.0)
	check("unsent events persist", a2.journal.outbox.size() == snapshot.outbox, "%d queued" % a2.journal.outbox.size())
	var b2 := w2.get_object(snapshot.bush_id)
	check("resource state persists by id", b2 != null and absf(b2.quantity - snapshot.bush) < 0.05)
	check("observer-placed objects persist", w2.get_object(snapshot.placed_id) != null)
	check("elapsed time persists", absf(w2.elapsed - snapshot.elapsed) < 0.01)
	await _free_world(w2)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


## Python and GDScript deliberation must agree on the shared fixture.
func test_deliberation() -> void:
	var path := ProjectSettings.globalize_path("res://").path_join("../tests/deliberation_cases.json")
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	check("deliberation fixture loads", data is Dictionary and data.has("cases"), path)
	if not data is Dictionary:
		return
	for c in data.cases:
		var d := Deliberation.deliberate(c.candidates, c.needs, c.history)
		var thought_ok: bool = d.thoughts.any(func(t): return str(t).begins_with(str(c.expect_thought)))
		check("deliberation: " + str(c.name), d.candidate.target == c.expect and thought_ok, "chose %s; %s" % [d.candidate.target, " | ".join(d.thoughts)])
	# Thoughts from Python are display text only and are bounded.
	var raw: Array = ["ok", 7, {"x": 1}, "y".repeat(500)]
	for i in 20:
		raw.append("z")
	var cleaned := CognitionClient.sanitize_thoughts(raw)
	check("thoughts from Python are sanitised", cleaned.size() == CognitionClient.MAX_THOUGHTS and cleaned[0] == "ok" and cleaned[1].length() == CognitionClient.MAX_THOUGHT_LEN, str(cleaned.size()))


func test_dreaming() -> void:
	var d := Dreamer.new()
	check("no dream without new experience", not d.should_dream(1000.0, false))
	for i in 3:
		d.note_outcome({"action": "rest", "target": "self", "success": true, "kind": "self"})
		d.note_outcome({"action": "gather", "target": "t%d" % i, "success": true, "kind": "tree", "resource": "wood", "label": "tree"})
	for i in 2:
		d.note_outcome({"action": "eat", "target": "bad-bush", "success": false, "kind": "berry_bush", "label": "the berry bush (3,4)"})
	d.note_salient("Found the berry bush unable to provide eat (depleted)")
	d.note_salient("Found the berry bush unable to provide eat (depleted)")
	check("dreams when rested after enough experience", d.should_dream(1000.0, false))
	var r := d.dream({"elapsed": 1000.0, "tools": {}, "built": {}, "ideas": [], "project": {}})
	var bps: Array = r.ideas.map(func(i): return i.bp)
	check("a dream replays salient memories", str(r.text).begins_with("Dreamt about the time I found"), r.text)
	check("dreaming turns hardship into ideas", bps.has("campfire") and bps.has("axe") and bps.has("berry_patch"), str(bps))
	check("dreaming forms insights about unreliable places", r.insights.any(func(t): return str(t).contains("cannot count on")), str(r.insights))
	var again := d.dream({"elapsed": 2000.0, "tools": {}, "built": {}, "ideas": bps, "project": {}})
	check("ideas and insights are not repeated", again.ideas.is_empty() and again.insights.is_empty(), str(again))
	var stalled := d.dream({"elapsed": 5000.0, "tools": {}, "built": {}, "ideas": [], "project": {"bp": "campfire"}, "project_progress_at": 1000.0})
	check("a stalled project is doubted and abandoned", stalled.abandon != "", stalled.abandon)
	var d2 := Dreamer.new()
	d2.apply_save(JSON.parse_string(JSON.stringify(d.to_save())))
	check("dream state persists", d2.dreams == d.dreams and d2.stats.outdoor_rests == 3 and d2.told.size() == d.told.size())


## Drives a structure through the agent's own action code: plan from an
## idea, deliver materials, work until the site becomes a campfire.
func test_construction() -> void:
	var w := await _spawn_world()
	var agent := w.primary_agent()
	agent.set_physics_process(false)
	agent.ideas = [{"bp": "campfire", "priority": 18.0, "why": "I keep resting on bare grass"}]
	agent.needs.load_values({"hunger": 10, "thirst": 10, "energy": 90, "curiosity": 50})
	check("no projects are planned before the land is known", not agent.build_candidates().any(func(c): return c.action == "plan"))
	for rid in ["r1", "r2", "r3"]:
		agent.visited_regions[rid] = 0.0
	var cands := agent.build_candidates()
	var plan: Array = cands.filter(func(c): return c.action == "plan")
	check("an idea is offered as a plan candidate", plan.size() == 1 and plan[0].target == "idea:campfire" and str(plan[0].label).begins_with("plan to build a campfire"), str(plan))
	check("candidates carry duration, effects and a label", cands.all(func(c): return c.has("duration") and c.has("effects") and c.has("label")))
	agent.action = plan[0].duplicate()
	agent._complete()
	var site := w.get_object(str(agent.project.get("site", ""))) as ConstructionSite
	check("planning places a construction site near home", site != null and agent.known.has(site.object_id), str(agent.project))
	if site == null:
		await _free_world(w)
		return
	check("the site blocks its footprint", not w.nav.walkable(w.nav.to_cell(site.center())))
	check("the site refuses work without materials", not site.can_perform("build", agent))
	agent.inventory.wood = 3
	agent.inventory.stone = 1
	var gathers: Array = agent.build_candidates().filter(func(c): return c.action == "gather" and c.get("plan", false))
	var rocks_known: bool = agent.known.values().any(func(bl): return bl.get("kind", "") == "rock")
	check("gathering for the project is flagged as committed", (not gathers.is_empty() or not rocks_known) and gathers.all(func(c): return c.resource == "stone"), str(gathers.map(func(c): return c.resource)))
	var site_id := site.object_id
	var guard := 0
	while w.get_object(site_id) != null and guard < 8:
		guard += 1
		if site.remaining().has("stone") and agent.inventory.stone == 0:
			agent.inventory.stone = 1
		agent.action = {"action": "build", "target": site_id, "kind": "site", "distance": 0}
		agent._target = site
		agent._complete()
	var fire: Array = w.interactables().filter(func(o): return o is Campfire)
	check("building through the agent finishes the structure", w.get_object(site_id) == null and fire.size() == 1 and agent.project.is_empty() and int(agent.built_counts.get("campfire", 0)) == 1, "%d steps" % guard)
	if not fire.is_empty():
		check("the campfire blocks movement and is known", not w.nav.walkable(w.nav.to_cell(fire[0].center())) and agent.known.has(fire[0].object_id))
		check("resting by the campfire restores more than the grass", fire[0].perform("rest", agent).effect > 1.0)
		var rest: Array = agent.build_candidates().filter(func(c): return c.action == "rest" and c.target == fire[0].object_id)
		check("the campfire is offered for resting", rest.size() == 1 and rest[0].affordance > 1.0)
	# Built objects and an unfinished site persist.
	agent.project = {}
	var site2 := w.start_site("storage", agent._choose_site("storage", {}))
	agent.inventory.wood = 2
	site2.perform("build", agent)
	var path := "user://test_built.json"
	SaveManager.write(path, SaveManager.capture(w))
	var fire_id: String = fire[0].object_id if not fire.is_empty() else ""
	var site2_id := site2.object_id
	await _free_world(w)
	var w2 := await _spawn_world()
	SaveManager.apply(w2, SaveManager.read(path))
	var s2 := w2.get_object(site2_id) as ConstructionSite
	check("built structures persist", w2.get_object(fire_id) is Campfire)
	check("unfinished sites persist with their progress", s2 != null and int(s2.delivered.get("wood", 0)) == 2 and s2.remaining().get("wood", 0) == 2)
	check("restored sites block movement", s2 != null and not w2.nav.walkable(w2.nav.to_cell(s2.center())))
	await _free_world(w2)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func test_tools_and_storage() -> void:
	var w := await _spawn_world()
	var agent := w.primary_agent()
	agent.set_physics_process(false)
	agent.needs.load_values({"hunger": 10, "thirst": 10, "energy": 90, "curiosity": 50})
	agent.project = {"bp": "axe", "started": 0.0}
	agent.inventory.wood = 2
	agent.inventory.stone = 1
	var craft: Array = agent.build_candidates().filter(func(c): return c.action == "craft")
	check("crafting is offered once materials are carried", craft.size() == 1 and craft[0].target == "project:axe")
	agent.action = craft[0].duplicate() if not craft.is_empty() else {"action": "craft", "target": "project:axe"}
	agent._complete()
	check("crafting consumes materials and grants the tool", agent.tools.has("axe") and agent.inventory.wood == 0 and agent.inventory.stone == 0 and agent.project.is_empty())
	var tree_c := {"action": "gather", "target": "t", "distance": 0, "resource": "wood"}
	check("the axe makes chopping faster", agent._action_duration(tree_c) < EchoAgent.ACTION_TIME.gather)
	agent.tools["basket"] = true
	check("a basket raises carrying capacity", agent.carry_cap("wood") == EchoAgent.CARRY_CAP.wood + EchoAgent.BASKET_BONUS)
	agent.project = {"bp": "basket"}
	agent.inventory.wood = 5
	agent.inventory.stone = 2
	check("only surplus materials are stored", agent.storable() == {"wood": 2, "stone": 2}, str(agent.storable()))
	var shelter: Shelter = w.interactables().filter(func(o): return o is Shelter)[0]
	shelter.perform("rest", agent)
	check("resting in the shelter keeps what the project needs", agent.inventory.wood == 3 and shelter.storage.get("wood", 0) == 2)
	agent.inventory.wood = 1
	check("the shelter store is drawn on for the project", shelter.can_perform("gather", agent))
	var got: Dictionary = shelter.perform("gather", agent).get("yield", {})
	check("withdrawing yields only what the project needs", got == {"wood": 2} and not shelter.storage.has("wood"), str(got))
	await _free_world(w)


func test_paths_and_bridges() -> void:
	var w := await _spawn_world()
	var agent := w.primary_agent()
	agent.set_physics_process(false)
	var tiles: Array = []
	for x in range(16, 30):
		var t := Vector2i(x, 26)
		if w.layout.is_land(t) and not w.layout.is_path(t) and tiles.size() < 4:
			tiles.append([t.x, t.y])
	var laid := w.lay_path(tiles)
	var t0 := Vector2i(int(tiles[0][0]), int(tiles[0][1]))
	var cell := w.nav.to_cell(Vector2(t0 * World.TILE) + Vector2(8, 8))
	check("laying a path changes the terrain", laid == tiles.size() and w.layout.is_path(t0), "%d tiles" % laid)
	check("paths are cheaper for route planning", is_equal_approx(w.nav.astar.get_point_weight_scale(cell), World.PATH_WEIGHT))
	var pond := w.get_object("mirror_pond/pond") as WaterSource
	var r := pond.tile_rect()
	var row := r.position.y + r.size.y / 2
	var west := w.nav.nearest_walkable(w.nav.to_cell(Vector2(Vector2i(r.position.x - 1, row) * World.TILE) + Vector2(32, 32)), 1)
	var east := w.nav.nearest_walkable(w.nav.to_cell(Vector2(Vector2i(r.end.x, row) * World.TILE) + Vector2(32, 32)), 1)
	var before := NavGrid.path_length(w.nav.cell_path(west, east))
	# The agent notices the detour and dreams of a bridge.
	var detour := 2.0 * float(r.size.x + 5)
	agent._check_detour(Vector2i(r.position.x - 3, row), Vector2i(r.end.x + 2, row), detour)
	agent._check_detour(Vector2i(r.position.x - 3, row), Vector2i(r.end.x + 2, row), detour)
	var dr := agent.dreamer.dream({"elapsed": 9999.0, "tools": {}, "built": {}, "ideas": [], "project": {}})
	var bridge_ideas: Array = dr.ideas.filter(func(i): return i.bp == "bridge")
	check("repeated detours around a pond become a bridge idea", bridge_ideas.size() == 1, str(dr.ideas))
	var span: Array = []
	for x in range(r.position.x, r.end.x):
		span.append([x, row])
	if not bridge_ideas.is_empty():
		span = bridge_ideas[0].data.tiles
	check("a bridge is built across the pond", w.build_bridge(pond.object_id, span))
	var after := NavGrid.path_length(w.nav.cell_path(west, east))
	check("the bridge shortens the way across", after > 0.0 and after < before - World.TILE, "%.0f px -> %.0f px" % [before, after])
	var shapes := pond.get_children().filter(func(c): return c is CollisionShape2D).size()
	check("the rest of the pond stays solid", shapes >= 2 and not w.nav.walkable(w.nav.to_cell(Vector2(r.position * World.TILE) + Vector2(8, 8))), "%d collision shapes" % shapes)
	var path := "user://test_terrain.json"
	SaveManager.write(path, SaveManager.capture(w))
	await _free_world(w)
	var w2 := await _spawn_world()
	SaveManager.apply(w2, SaveManager.read(path))
	check("paths and bridges persist", w2.layout.is_path(t0) and w2.nav.walkable(w2.nav.to_cell(Vector2(Vector2i(int(span[1][0]), int(span[1][1])) * World.TILE) + Vector2(32, 32))))
	await _free_world(w2)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func test_day_and_night() -> void:
	var w := await _spawn_world()
	var agent := w.primary_agent()
	agent.set_physics_process(false)
	check("the world starts in daylight", not w.is_night() and w.light_level() == 1.0 and w.day_number() == 1, w.clock_text())
	var to_night := (World.NIGHT_START + 0.05 - World.START_TIME) * World.DAY_LENGTH
	w.elapsed = to_night
	check("night falls and the light goes", w.is_night() and w.light_level() == 0.0, w.clock_text())
	w.elapsed = to_night + 0.4 * World.DAY_LENGTH
	check("morning returns on the next day", not w.is_night() and w.day_number() == 2, w.clock_text())
	w.elapsed = to_night
	check("the agent sees less far in the dark", is_equal_approx(agent.perception_tiles(), EchoAgent.PERCEPTION_TILES * EchoAgent.NIGHT_SIGHT))
	var cands := agent.build_candidates()
	var rest: Array = cands.filter(func(c): return c.action == "rest" and c.target == "self")
	check("options are marked as being at night", rest.size() == 1 and rest[0].get("night", false) == true)
	var n := {"hunger": 20.0, "thirst": 20.0, "energy": 60.0, "curiosity": 60.0, "ambition": 10.0}
	var day_rest := LocalPolicy.candidate_urgency({"action": "rest", "target": "self"}, n)
	var night_rest := LocalPolicy.candidate_urgency({"action": "rest", "target": "self", "night": true}, n)
	var night_roam := LocalPolicy.candidate_urgency({"action": "explore", "target": "1,1", "night": true}, n)
	check("night makes sleep urgent and roaming unattractive", night_rest > day_rest + 20.0 and night_roam < LocalPolicy.urgency("explore", n) * 0.6)
	var tired := Needs.new()
	var rested := Needs.new()
	tired.tick(10.0, false, false, true)
	rested.tick(10.0, false, false, false)
	check("staying awake at night is more tiring", tired.values.energy < rested.values.energy)
	var spot := _free_tile(w, agent.tile(), 1)
	w._spawn("campfire", "test/fire", spot, "spawn_clearing", false, Vector2i.ZERO, {"built": true})
	check("a campfire lights up the dark", is_equal_approx(agent.perception_tiles(), EchoAgent.PERCEPTION_TILES) or spot.distance_to(agent.tile()) > Campfire.LIGHT_RADIUS_TILES, "fire at %s" % spot)
	await _free_world(w)


func test_finite_and_renewable() -> void:
	var w := await _spawn_world()
	var agent := w.primary_agent()
	agent.set_physics_process(false)
	var bush: BerryBush = w.interactables().filter(func(o): return o is BerryBush and not o.cultivated)[0]
	var eaten := 0
	for i in 20:
		if bush.exhausted():
			break
		bush.quantity = maxf(bush.quantity, 1.0)
		if bush.perform("eat", null).success:
			eaten += 1
	bush.simulate(2000.0)
	check("a wild bush gives out for good", eaten == int(bush.lifetime) and bush.exhausted() and not bush.available() and bush.quantity == 0.0, "%d eaten" % eaten)
	check("a spent source says so", bush.describe().exhausted == true and bush.describe().yield_left == 0.0)
	var tree: TreeResource = w.interactables().filter(func(o): return o is TreeResource)[0]
	var y1: Dictionary = tree.perform("gather", null).get("yield", {})
	var y2: Dictionary = tree.perform("gather", null).get("yield", {})
	check("cutting trees yields seeds now and then", not y1.has("seeds") and y2.get("seeds", 0) == 1, "%s %s" % [y1, y2])
	# A cultivated bush never runs out but needs tending.
	var patch := w._spawn("berry_bush", "test/patch", _free_tile(w, agent.tile(), 3), "spawn_clearing", false, Vector2i.ZERO, {"built": true, "cultivated": true}) as BerryBush
	for i in 20:
		patch.quantity = 3.0
		patch.perform("eat", null)
	check("a planted bush never runs out", not patch.exhausted() and patch.harvested >= 20.0)
	patch.quantity = 0.0
	patch.since_tended = 0.0
	patch.simulate(60.0)
	var tended_growth := patch.quantity
	patch.quantity = 0.0
	patch.since_tended = Interactable.NEGLECT_AFTER + 1.0
	patch.simulate(60.0)
	check("a neglected planting grows slowly", patch.neglected() and patch.quantity < tended_growth * 0.5, "%.2f vs %.2f" % [patch.quantity, tended_growth])
	agent._learn(patch)
	check("the agent wants to tend what it neglects", agent.build_candidates().any(func(c): return c.action == "tend" and c.target == patch.object_id))
	check("tending restores the planting", patch.perform("tend", agent).success and not patch.neglected())
	# Seeds become a sapling, then a tree.
	agent.needs.load_values({"hunger": 10, "thirst": 10, "energy": 90, "curiosity": 50})
	agent.project = {}
	var site := w.start_site("sapling", agent._choose_site("sapling", {}))
	check("a sapling can be planted near home", site != null)
	if site != null:
		agent.project = {"bp": "sapling", "site": site.object_id, "started": 0.0}
		agent.inventory.seeds = 1
		var sid := site.object_id
		for i in 4:
			if w.get_object(sid) == null:
				break
			agent.action = {"action": "build", "target": sid, "kind": "site", "distance": 0}
			agent._target = site
			agent._complete()
		var young: Array = w.interactables().filter(func(o): return o is TreeResource and o.cultivated)
		check("planting turns a seed into a young tree", young.size() == 1 and young[0].growing() and not young[0].available() and agent.inventory.seeds == 0)
		if not young.is_empty():
			var t: TreeResource = young[0]
			t.simulate(TreeResource.GROW_TIME * 0.5)
			t.since_tended = 0.0
			t.simulate(TreeResource.GROW_TIME * 0.6)
			check("a tended sapling grows into a tree that can be cut", not t.growing() and t.available() and t.label == "tree", "growth %.2f" % t.growth)
			# Finite and planted state persists.
			var path := "user://test_renew.json"
			SaveManager.write(path, SaveManager.capture(w))
			var ids := [bush.object_id, t.object_id]
			await _free_world(w)
			var w2 := await _spawn_world()
			SaveManager.apply(w2, SaveManager.read(path))
			var b2 := w2.get_object(ids[0])
			var t2 := w2.get_object(ids[1]) as TreeResource
			check("spent wild sources stay spent after a reload", b2 != null and b2.exhausted() and not b2.available())
			check("planted trees persist as cultivated", t2 != null and t2.cultivated and not t2.growing())
			await _free_world(w2)
			DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
			return
	await _free_world(w)


func test_progress() -> void:
	check("life starts at Surviving", Progression.stage_index({}, {}) == 0)
	check("a fire and a tool mean Settling", Progression.stage_index({"campfire": 1}, {"axe": true}) == 1)
	var nxt := Progression.next_missing({"campfire": 1}, {"axe": true})
	check("the next stage asks for food and trees grown by hand", nxt == {"berry_patch": 2, "sapling": 2}, str(nxt))
	check("stages are reached in order", Progression.stage_index({"house": 1, "storage": 1, "path": 1}, {}) == 0)
	var n := Needs.new()
	var before := float(n.values.ambition)
	n.tick(100.0, false)
	check("ambition grows with time", n.values.ambition > before + 10.0)
	var calm := {"hunger": 20.0, "thirst": 20.0, "energy": 80.0, "curiosity": 40.0, "ambition": 0.0}
	var driven := calm.duplicate()
	driven.ambition = 90.0
	check("ambition makes projects more urgent", LocalPolicy.urgency("plan", driven) > LocalPolicy.urgency("plan", calm) + 20.0)
	n.satisfy("achieve")
	check("achievement satisfies ambition", n.values.ambition < before + 10.0 - 15.0)
	var d := Dreamer.new()
	var r := d.dream({"elapsed": 1.0, "ambition": 80.0, "next": {"berry_patch": 2, "sapling": 2}, "next_stage": "Sustaining", "seeds": 1,
		"exhausted": {"berry_bush": 3, "tree": 2}, "tools": {}, "built": {}, "ideas": [], "project": {}})
	var bps: Array = r.ideas.map(func(i): return i.bp)
	check("ambition and scarcity dream of renewal", bps.has("berry_patch") and bps.has("sapling"), str(r.ideas))
	check("dreams notice nature running out", r.insights.any(func(t): return str(t).contains("dying out")) and r.insights.any(func(t): return str(t).contains("do not grow back")), str(r.insights))
	var patch_idea: Array = r.ideas.filter(func(i): return i.bp == "berry_patch")
	check("scarcity raises the priority of growing food", not patch_idea.is_empty() and float(patch_idea[0].priority) > 20.0)


func _free_tile(w: World, around: Vector2i, min_d: float) -> Vector2i:
	for r in range(int(min_d), 20):
		for y in range(around.y - r, around.y + r + 1):
			for x in range(around.x - r, around.x + r + 1):
				var t := Vector2i(x, y)
				if w.layout.in_bounds(t) and w.can_place("rock", t).ok:
					return t
	return Vector2i(-1, -1)


## Long-duration autonomous run at 8x. Checks survival, physical integrity
## (never inside an obstacle, never teleporting), behaviour coverage and
## animation coverage.
func test_survival() -> void:
	var w := await _spawn_world()
	var agent := w.primary_agent()
	w.set_speed(8.0)
	var frames := int(survival_minutes * 60.0 * 60.0 / 8.0)
	var max_need := {"hunger": 0.0, "thirst": 0.0}
	var min_energy := 100.0
	var inside_obstacle := 0
	var max_step := 0.0
	var anims := {}
	var outcomes := {}
	var memories := {}
	var prev := agent.global_position
	var start_seen := agent.explored_fraction()
	agent.action_finished.connect(func(_a, act, ok, _n): outcomes["%s:%s" % [act, ok]] = int(outcomes.get("%s:%s" % [act, ok], 0)) + 1)
	for f in frames:
		await get_tree().physics_frame
		var p := agent.global_position
		max_step = maxf(max_step, p.distance_to(prev))
		prev = p
		if not w.nav.walkable(w.nav.to_cell(p)) and not agent.inside_shelter:
			inside_obstacle += 1
		max_need.hunger = maxf(max_need.hunger, agent.needs.values.hunger)
		if agent.needs.values.thirst >= 99.0 and max_need.thirst < 99.0:
			print("  DIAG thirst maxed at %s; source=%s status=%s action=%s reason=%s" % [World.format_time(w.elapsed), agent.decision_source, agent.mind.status, agent.action, agent.reason])
			for m in agent.journal.recent.slice(0, 8):
				print("    ", m.text)
		max_need.thirst = maxf(max_need.thirst, agent.needs.values.thirst)
		min_energy = minf(min_energy, agent.needs.values.energy)
		anims[agent.anim_name] = true
	for m in agent.journal.recent:
		memories[str(m.get("action", ""))] = true
	for e in agent.journal.outbox:
		memories[str(e.get("action", ""))] = true
	var limit := EchoAgent.SPEED * EchoAgent.PATH_SPEED * 8.0 / 60.0 + 1.0
	print("  survival: %s sim, outcomes %s" % [World.format_time(w.elapsed), outcomes])
	print("  peaks: hunger %.0f thirst %.0f min energy %.0f; explored %.0f%% -> %.0f%%; regions %s" % [max_need.hunger, max_need.thirst, min_energy, start_seen * 100, agent.explored_fraction() * 100, agent.visited_regions.keys()])
	print("  animations: %s" % [anims.keys()])
	print("  cognition: %d python / %d local decisions, status '%s', %d events queued" % [agent.mind.decisions_remote, agent.mind.decisions_local, agent.mind.status, agent.journal.outbox.size()])
	check("agent never enters an obstacle cell", inside_obstacle == 0, "%d frames" % inside_obstacle)
	check("agent never teleports", max_step <= limit, "max step %.1f px (limit %.1f)" % [max_step, limit])
	check("hunger kept below starvation", max_need.hunger < 100.0, "peak %.0f" % max_need.hunger)
	check("thirst kept below dehydration", max_need.thirst < 100.0, "peak %.0f" % max_need.thirst)
	check("energy never exhausted", min_energy > 0.0, "min %.0f" % min_energy)
	check("autonomously ate and drank", int(outcomes.get("eat:true", 0)) > 0 and int(outcomes.get("drink:true", 0)) > 0)
	check("explored beyond spawn", agent.visited_regions.size() >= 3 and agent.explored_fraction() > start_seen + 0.1, "%d regions" % agent.visited_regions.size())
	check("formed discovery memories", memories.has("discover"))
	check("dreamed while resting", agent.dreamer.dreams > 0, "%d dreams, last: %s" % [agent.dreamer.dreams, agent.dreamer.last_text])
	if survival_minutes >= 30.0:
		var made := int(outcomes.get("craft:true", 0)) + int(outcomes.get("build:true", 0))
		check("created something of its own accord", made > 0 and (not agent.tools.is_empty() or not agent.built_counts.is_empty()), "tools %s, built %s" % [agent.tools.keys(), agent.built_counts])
		var fails := int(outcomes.get("build:false", 0))
		check("construction does not get stuck failing", fails <= maxi(3, made), "%d failed builds" % fails)
	print("  made: tools %s, built %s, ideas %s, project %s" % [agent.tools.keys(), agent.built_counts, agent.ideas.map(func(i): return i.bp), agent.project.get("bp", "-")])
	print("  life: %s, stage %s, ambition %.0f, wild sources spent %s" % [w.clock_text(), Progression.stage_name(agent.stage), agent.needs.values.ambition, agent.exhausted_counts()])
	if survival_minutes >= 30.0:
		check("lived through several days and nights", w.day_number() >= 3 and memories.has("nightfall"), w.clock_text())
		check("moved beyond mere survival", agent.stage >= 1, Progression.stage_name(agent.stage))
	var core := ["idle", "walk"]
	var have_core := core.all(func(a): return anims.has(a))
	var acting := anims.keys().filter(func(a): return a.begins_with("gather") or a.begins_with("eat") or a.begins_with("drink") or a.begins_with("interact")).size()
	check("animation states cover idle, walk and interactions", have_core and acting >= 2, str(anims.keys()))
	if online:
		check("decisions came from Python while online", agent.mind.decisions_remote > 0, "%d remote / %d local" % [agent.mind.decisions_remote, agent.mind.decisions_local])
		check("Python acknowledged queued events", agent.journal.outbox.size() < 100, "%d queued" % agent.journal.outbox.size())
	await _free_world(w)

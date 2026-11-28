extends Node
## Headless scenario tests for the Godot simulation.
##
##   godot --headless --path godot --fixed-fps 60 res://tests/test_runner.tscn -- --offline --fresh --no-autosave [--survival-minutes=N] [--online]
##
## Each test instantiates the real world scene. Results are printed as
## "PASS"/"FAIL" lines plus a JSON summary; the exit code is the failure count.

const WORLD := preload("res://scenes/world/world.tscn")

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
	await test_survival()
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
	c.decided.connect(func(cand, _r, src): got.append([cand.target, src]))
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
	var limit := EchoAgent.SPEED * 8.0 / 60.0 + 1.0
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
	var core := ["idle", "walk"]
	var have_core := core.all(func(a): return anims.has(a))
	var acting := anims.keys().filter(func(a): return a.begins_with("gather") or a.begins_with("eat") or a.begins_with("drink") or a.begins_with("interact")).size()
	check("animation states cover idle, walk and interactions", have_core and acting >= 2, str(anims.keys()))
	if online:
		check("decisions came from Python while online", agent.mind.decisions_remote > 0, "%d remote / %d local" % [agent.mind.decisions_remote, agent.mind.decisions_local])
		check("Python acknowledged queued events", agent.journal.outbox.size() < 100, "%d queued" % agent.journal.outbox.size())
	await _free_world(w)

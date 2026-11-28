class_name Dreamer
extends RefCounted
## Dreaming: offline consolidation of experience while the agent rests.
##
## While awake the agent reports what happened (note_outcome, note_detour,
## note_salient). When it rests long enough after enough new experience,
## dream() replays the most salient moments and draws conclusions:
##
##   * insights  beliefs about the world ("the bush at 12,30 is unreliable",
##               "water is a long walk from where I live")
##   * ideas     projects that would remove a recurring hardship, with a
##               priority and the reason ("I keep resting on bare grass ->
##               build a campfire")
##   * doubts    a stalled project is abandoned rather than pursued forever
##
## Ideas only become actions through deliberation: the agent is *offered* a
## "plan" candidate for its best ideas and decides like for anything else.

const DREAM_GAP := 150.0         ## sim seconds between ordinary dreams
const DEEP_DREAM_GAP := 60.0     ## ... when resting in a shelter or house
const MIN_NEW_OUTCOMES := 4
const STALL_LIMIT := 900.0       ## a project with no progress this long is abandoned
const SALIENT_CAP := 12
const TRIP_CAP := 12
const AMBITION_DREAMS := 55.0    ## above this, dreams also aim at the next stage of life

var last_dream := -1e9
var outcomes_since := 0
var dreams := 0
var last_text := ""
var stats := _blank_stats()
var target_log := {}   # target -> {ok, fail, label, dist_sum, uses, kind}
var detours := {}      # "pond:axis:index" -> {pond, tiles, count}
var pond_use := {}     # pond id -> successful drinks
var salient: Array = []
var told := {}         # insight keys already voiced


static func _blank_stats() -> Dictionary:
	return {"outdoor_rests": 0, "wood_gathers": 0, "stone_gathers": 0, "food_gathers": 0,
		"cap_hits": 0, "deposits": 0, "food_fails": 0, "eat_trips": [], "drink_trips": []}


## info: action, target, success, label, kind (target kind), resource,
## distance (tiles walked), cap_hit, deposited (items stored)
func note_outcome(info: Dictionary) -> void:
	outcomes_since += 1
	var a := str(info.get("action", ""))
	var ok: bool = info.get("success", false)
	var target := str(info.get("target", ""))
	var kind := str(info.get("kind", ""))
	var dist := float(info.get("distance", 0.0))
	if target != "" and target != "self" and target != "inventory" and not target.begins_with("idea:") and not target.begins_with("project:") and a not in ["explore", "search"]:
		var t: Dictionary = target_log.get(target, {"ok": 0, "fail": 0, "label": "", "dist_sum": 0.0, "uses": 0, "kind": kind})
		t[("ok" if ok else "fail")] = int(t[("ok" if ok else "fail")]) + 1
		t.label = str(info.get("label", t.label))
		if ok:
			t.uses = int(t.uses) + 1
			t.dist_sum = float(t.dist_sum) + dist
		target_log[target] = t
	if not ok:
		if a == "eat" or (a == "gather" and info.get("resource") == "food"):
			stats.food_fails += 1
		return
	match a:
		"rest":
			if kind == "self":
				stats.outdoor_rests += 1
		"gather":
			match str(info.get("resource", "")):
				"wood": stats.wood_gathers += 1
				"stone": stats.stone_gathers += 1
				"food": stats.food_gathers += 1
			if info.get("cap_hit", false):
				stats.cap_hits += 1
		"eat":
			if target != "inventory":
				_push_trip("eat_trips", dist)
		"drink":
			_push_trip("drink_trips", dist)
			pond_use[target] = int(pond_use.get(target, 0)) + 1
	if int(info.get("deposited", 0)) > 0:
		stats.deposits += 1


func _push_trip(key: String, d: float) -> void:
	var arr: Array = stats[key]
	arr.append(d)
	if arr.size() > TRIP_CAP:
		arr.pop_front()


## A walk that went around a pond the straight line crossed.
func note_detour(pond_id: String, tiles: Array) -> void:
	if tiles.is_empty():
		return
	var horizontal: bool = tiles.size() < 2 or tiles[0][1] == tiles[1][1]
	var key := "%s:%s:%d" % [pond_id, "h" if horizontal else "v", int(tiles[0][1] if horizontal else tiles[0][0])]
	var d: Dictionary = detours.get(key, {"pond": pond_id, "tiles": tiles, "count": 0})
	d.count = int(d.count) + 1
	detours[key] = d


func note_salient(text: String) -> void:
	if text == "" or salient.has(text):
		return
	salient.push_front(text)
	if salient.size() > SALIENT_CAP:
		salient.pop_back()


func should_dream(elapsed: float, deep: bool) -> bool:
	return outcomes_since >= MIN_NEW_OUTCOMES and elapsed - last_dream >= (DEEP_DREAM_GAP if deep else DREAM_GAP)


static func _avg(arr: Array) -> float:
	if arr.is_empty():
		return 0.0
	var s := 0.0
	for v in arr:
		s += float(v)
	return s / arr.size()


## ctx: elapsed, tools {name: true}, built {blueprint: count}, ideas [blueprint ids],
## project {} (active project or empty), project_progress_at (sim time of last progress)
## Returns {text, insights: [String], ideas: [{bp, priority, why, data}], abandon: String}
func dream(ctx: Dictionary) -> Dictionary:
	last_dream = float(ctx.get("elapsed", 0.0))
	outcomes_since = 0
	dreams += 1
	var out := {"text": "", "insights": [], "ideas": [], "abandon": ""}
	# Replay: the two most salient recent moments.
	var replay: Array = salient.slice(0, 2)
	salient = salient.slice(2)
	out.text = ("Dreamt about " + ", and about ".join(replay.map(func(t): return _as_memory(t)))) if not replay.is_empty() else "Slept deeply, without dreams"
	last_text = out.text
	# Insights about unreliable places.
	for target in target_log:
		var t: Dictionary = target_log[target]
		var key: String = "unreliable:" + str(target)
		if int(t.fail) >= 2 and int(t.fail) > int(t.ok) and not told.has(key):
			told[key] = true
			out.insights.append("Realised I cannot count on %s: it failed me %d of %d times" % [t.label if t.label != "" else target, t.fail, int(t.fail) + int(t.ok)])
	var water_far: bool = _avg(stats.drink_trips) >= 10.0 and stats.drink_trips.size() >= 3
	var food_far: bool = _avg(stats.eat_trips) >= 8.0 and stats.eat_trips.size() >= 3
	if water_far and not told.has("water_far"):
		told["water_far"] = true
		out.insights.append("Noticed water is a long walk from where I rest (about %.0f tiles each way)" % _avg(stats.drink_trips))
	if food_far and not told.has("food_far"):
		told["food_far"] = true
		out.insights.append("Noticed food is far away (about %.0f tiles per meal)" % _avg(stats.eat_trips))
	# Ideas: hardships that a project would remove.
	var tools: Dictionary = ctx.get("tools", {})
	var built: Dictionary = ctx.get("built", {})
	var have: Array = ctx.get("ideas", [])
	var project: Dictionary = ctx.get("project", {})
	var busy := func(bp: String) -> bool: return have.has(bp) or str(project.get("bp", "")) == bp
	var ideas: Array = []
	if stats.outdoor_rests >= 3 and int(built.get("campfire", 0)) == 0:
		ideas.append({"bp": "campfire", "priority": 18.0, "why": "I keep resting on bare grass"})
	if stats.wood_gathers >= 3 and not tools.has("axe"):
		ideas.append({"bp": "axe", "priority": 14.0, "why": "chopping wood by hand is slow"})
	if stats.cap_hits >= 2 and not tools.has("basket"):
		ideas.append({"bp": "basket", "priority": 12.0, "why": "my hands are full before the work is done"})
	if stats.stone_gathers >= 3 and not tools.has("pickaxe"):
		ideas.append({"bp": "pickaxe", "priority": 10.0, "why": "breaking stone by hand is slow"})
	# Finite nature: spent wild sources call for growing my own.
	var spent: Dictionary = ctx.get("exhausted", {})
	var dead_bushes := int(spent.get("berry_bush", 0))
	var dead_trees := int(spent.get("tree", 0))
	if dead_bushes >= 2 and not told.has("bushes_dying"):
		told["bushes_dying"] = true
		out.insights.append("Realised the wild berry bushes are dying out (%d spent for good); I must grow my own food" % dead_bushes)
	if dead_trees >= 2 and not told.has("trees_dying"):
		told["trees_dying"] = true
		out.insights.append("Realised the trees I cut do not grow back (%d stumps); I should plant new ones" % dead_trees)
	if (food_far or stats.food_fails >= 2 or dead_bushes >= 1) and int(built.get("berry_patch", 0)) < 4:
		ideas.append({"bp": "berry_patch", "priority": 16.0 + 6.0 * mini(2, dead_bushes), "why": "wild food is running out" if dead_bushes > 0 else "food is far away or keeps running out"})
	if (dead_trees >= 1 or stats.wood_gathers >= 4) and int(built.get("sapling", 0)) < 4:
		if int(ctx.get("seeds", 0)) > 0:
			ideas.append({"bp": "sapling", "priority": 14.0 + 4.0 * mini(2, dead_trees), "why": "the trees will not last forever"})
		elif not told.has("keep_seeds"):
			told["keep_seeds"] = true
			out.insights.append("Thought I should keep the seeds from the trees I cut, to plant new ones")
	if stats.deposits >= 2 and int(built.get("storage", 0)) == 0:
		ideas.append({"bp": "storage", "priority": 8.0, "why": "I need somewhere to keep materials"})
	if water_far and int(built.get("campfire", 0)) > 0 and int(built.get("house", 0)) == 0 and not pond_use.is_empty():
		var best_pond := ""
		for p in pond_use:
			if best_pond == "" or int(pond_use[p]) > int(pond_use[best_pond]):
				best_pond = p
		ideas.append({"bp": "house", "priority": 12.0, "why": "living closer to water would save long walks", "data": {"pond": best_pond}})
	for target in target_log:
		var t: Dictionary = target_log[target]
		if int(t.uses) >= 4 and float(t.dist_sum) / int(t.uses) >= 7.0 and not told.has("path:" + target):
			ideas.append({"bp": "path", "priority": 10.0, "why": "I walk to %s often" % (t.label if t.label != "" else target), "data": {"target": target}, "key": "path:" + target})
			break
	for key in detours:
		var d: Dictionary = detours[key]
		if int(d.count) >= 2 and not told.has("bridge:" + key):
			ideas.append({"bp": "bridge", "priority": 14.0, "why": "I keep walking all the way around the pond", "data": {"pond": d.pond, "tiles": d.tiles}, "key": "bridge:" + key})
			break
	# Ambition: wanting more than survival. Aim at what the next stage lacks.
	if float(ctx.get("ambition", 0.0)) >= AMBITION_DREAMS:
		var nxt: Dictionary = ctx.get("next", {})
		for bp in nxt:
			if bp == "sapling" and int(ctx.get("seeds", 0)) == 0:
				continue
			ideas.append({"bp": bp, "priority": 12.0, "why": "I want to reach %s, not only survive" % str(ctx.get("next_stage", "the next stage")).to_lower()})
	var chosen := {}
	for idea in ideas:
		if busy.call(idea.bp) or chosen.has(idea.bp):
			continue
		chosen[idea.bp] = true
		if idea.has("key"):
			told[idea.key] = true
		out.ideas.append(idea)
	# Doubt: a project that has not progressed in a long time is dropped.
	if not project.is_empty() and float(ctx.get("elapsed", 0.0)) - float(ctx.get("project_progress_at", 0.0)) > STALL_LIMIT:
		out.abandon = "Gave up on the %s: it has not progressed in a long time" % Blueprints.display(str(project.get("bp", "")))
	return out


## "Found the bush depleted" -> "the time I found the bush depleted".
static func _as_memory(s: String) -> String:
	var l := _lower_first(s)
	return ("the time " + l) if l.begins_with("the ") else ("the time I " + l)


static func _lower_first(s: String) -> String:
	return s.substr(0, 1).to_lower() + s.substr(1) if s != "" else s


func to_save() -> Dictionary:
	return {"last_dream": last_dream, "outcomes_since": outcomes_since, "dreams": dreams, "last_text": last_text,
		"stats": stats, "target_log": target_log, "detours": detours, "pond_use": pond_use, "salient": salient, "told": told}


func apply_save(d: Variant) -> void:
	if not d is Dictionary:
		return
	last_dream = float(d.get("last_dream", last_dream))
	outcomes_since = int(d.get("outcomes_since", 0))
	dreams = int(d.get("dreams", 0))
	last_text = str(d.get("last_text", ""))
	var st: Variant = d.get("stats", {})
	stats = _blank_stats()
	if st is Dictionary:
		for k in stats:
			if not st.has(k):
				continue
			if stats[k] is Array:
				stats[k] = st[k] if st[k] is Array else []
			elif st[k] is float or st[k] is int:
				stats[k] = int(st[k])
	for pair in [["target_log", "target_log"], ["detours", "detours"], ["pond_use", "pond_use"], ["told", "told"]]:
		var v: Variant = d.get(pair[0], {})
		set(pair[1], v if v is Dictionary else {})
	var s: Variant = d.get("salient", [])
	salient = s if s is Array else []

class_name Executive
extends RefCounted
## Executive function: the layer between drives and deliberation that keeps
## the agent's behaviour purposeful and free of deadlocks.
##
## Every decision (think -> annotate):
##   1. forecast   water and food from beliefs (Forecast)
##   2. goals      generate a goal hierarchy from needs, forecast, traits and
##                 life stage: immediate > short > medium > long. Long-term
##                 goals spawn their own subordinate goals.
##   3. arbitrate  keep the active goal unless another beats it by a
##                 persistence-scaled margin; immediate survival always wins.
##   4. plan       GOAP over the symbolic state (Planner); banned strategies
##                 are skipped so a failed approach produces an alternative.
##   5. annotate   drop blacklisted candidates; give the candidates that carry
##                 out the plan's first step a goal bonus. Python and the local
##                 policy then deliberate exactly as before, so the executive
##                 guides choice without ever inventing an action.
##
## Every outcome (on_outcome): classify the failure, count it per target and
## per plan step, blacklist targets with failure-specific cooldowns and
## expiry conditions, ban strategies that keep failing, and run the loop
## monitors (repeated failure, interrupt thrash, stalls, goal oscillation,
## stationary idling). A recovery after an alert counts as adaptation.
##
## While moving or acting (should_interrupt): a critical need may abandon an
## action only if that action relieves no critical need. This is the fix for
## the hunger/thirst livelock (see docs/COGNITION.md).

const CRITICAL := 88.0
const SERVES := {"drink": "thirst", "fill": "thirst", "eat": "hunger", "rest": "energy"}
const LEVEL_BONUS := {"immediate": 12.0, "short": 24.0, "medium": 18.0, "long": 10.0}
const MAX_BONUS := 40.0
const COMMIT_BONUS := 15.0
const FALLBACK_BONUS := 14.0
const LEDGER_CAP := 40
const ALERT_CAP := 12
const STALL_OUTCOMES := 6
const INTERRUPT_WINDOW := 20.0
const INTERRUPT_LIMIT := 3
const OSCILLATION_WINDOW := 90.0
const STATIONARY_DECISIONS := 10
const UNMATCHED_LIMIT := 3
## Base cooldowns (seconds) by failure code, scaled by Traits.cooldown().
const COOLDOWN := {"depleted": 90.0, "unreachable": 60.0, "stuck": 60.0, "precondition": 45.0, "no_materials": 45.0, "failed": 60.0}
const STRATEGY_COOLDOWN := 120.0
const GOAL_BLOCK := 45.0
## Planted patches that make food reliable. A tended patch regrows about
## 2 berries/min against a demand of 1/min, so a few suffice. Without a
## target, "one more patch" could never be satisfied and ECHO planted
## endlessly (26 patches in an hour in testing).
const PATCH_TARGET := 4

var traits: Traits   ## shared with the agent

var goals: Array = []          ## current hierarchy, sorted by priority
var active: Dictionary = {}    ## active goal
var plan: Dictionary = {}      ## {ok, steps, cost, alt, considered}
var step := ""                 ## first step of the active plan
var forecast: Dictionary = {}
var ledger: Array = []         ## recent outcomes
var blacklist: Dictionary = {} ## "action|target" or "*|target" -> {until, code, cond, rev, why}
var bans: Dictionary = {}      ## "goal|step" -> {until, why}
var blocked_goals: Dictionary = {}   ## goal key -> until
var alerts: Array = []         ## [{t, type, text}]
var stats := {"decisions": 0, "loops": 0, "replans": 0, "recoveries": 0, "interrupts": 0, "blacklisted": 0, "bans": 0, "goals_done": 0}
var regen: Dictionary = {}     ## learned regrowth per kind, units/min
var rain_seen := 0.0
var time_seen := 0.0
var samples := {"water": [], "food": []}   ## [[t, local reserve]]

var _serial := 0
var _fails: Dictionary = {}       ## key -> [times]
var _step_fails: Dictionary = {}  ## "goal|step" -> count
var _unmatched := 0
var _interrupts: Array = []       ## times
var _switches: Array = []         ## [[t, goal key]]
var _positions: Array = []        ## [[tile, action, success]]
var _hold_until := -1.0           ## interrupts suspended until
var _commit := {}                 ## {need, until}
var _fallback_until := -1.0
var _lock_until := -1.0           ## active goal locked (oscillation)
var _alert_at := -1.0             ## last alert time (for recovery credit)
var _voiced: Dictionary = {}
var _near_miss_at := -1e9
var _nav_rev := 0
var _focus := {}                  ## {key, until}: a goal a language model asked to pursue
const FOCUS_TIME := 120.0


func _init(t: Traits = null) -> void:
	traits = t if t != null else Traits.new()


func new_decision_id(agent_id: String) -> String:
	_serial += 1
	return "%s-d%d" % [agent_id, _serial]


# --- perception hooks ------------------------------------------------------

## Called for every perceived object. Blacklist entries that waited for the
## target to become usable again expire when perception says it is.
func on_perceive(id: String, belief: Dictionary, prev: Dictionary, now: float) -> void:
	for key in ["*|" + id, "eat|" + id, "drink|" + id, "gather|" + id, "fill|" + id]:
		var e: Dictionary = blacklist.get(key, {})
		if not e.is_empty() and str(e.cond) == "available" and belief.get("available", false) and float(belief.get("quantity", 0.0)) >= 1.0:
			blacklist.erase(key)
	# Learn regrowth from repeated sightings (only increases count; harvesting is ours).
	if prev.is_empty() or not prev.has("quantity"):
		return
	var dt := now - float(prev.get("last_seen", now))
	var dq := float(belief.get("quantity", 0.0)) - float(prev.get("quantity", 0.0))
	var cap := float(belief.get("capacity", 0.0))
	if dt >= 5.0 and dt <= 900.0 and dq > 0.01 and float(prev.get("quantity", 0.0)) < cap:
		var kind := str(belief.get("kind", ""))
		var sample := dq / dt * 60.0
		regen[kind] = lerpf(float(regen.get(kind, sample)), sample, traits.trust_rate())


## Historical consumption: drinks and meals per minute over the last 10 minutes.
var consumed := {"water": [], "food": []}


func note_consumption(res: String, now: float) -> void:
	var arr: Array = consumed.get(res, [])
	arr.append(now)
	while not arr.is_empty() and now - float(arr[0]) > 600.0:
		arr.pop_front()
	consumed[res] = arr


func consumption_rate(res: String, now: float) -> float:
	var arr: Array = (consumed.get(res, []) as Array).filter(func(t): return now - float(t) <= 600.0)
	return arr.size() / 10.0


func observe_weather(raining: bool, dt: float) -> void:
	time_seen += dt
	if raining:
		rain_seen += dt


func rain_fraction() -> float:
	return rain_seen / time_seen if time_seen > 60.0 else 0.0


func on_nav_revision(rev: int) -> void:
	if rev == _nav_rev:
		return
	_nav_rev = rev
	for key in blacklist.keys():
		if str(blacklist[key].cond) == "nav":
			blacklist.erase(key)


# --- thinking --------------------------------------------------------------

## Updates forecast, goals and plan for this decision.
func think(agent: Node) -> void:
	var now: float = agent.world.elapsed
	stats.decisions += 1
	on_nav_revision(agent.world.nav.revision)
	_expire(now)
	forecast = Forecast.compute({
		"now": now, "here": agent.tile(), "home": agent.home_tile(), "beliefs": agent.known,
		"carried": {"water": int(agent.inventory.get("water", 0)), "food": int(agent.inventory.get("berries", 0))},
		"regen": regen, "rain_fraction": rain_fraction(), "horizon": traits.forecast_horizon(), "trend": _trends(now)})
	for res in ["water", "food"]:
		var arr: Array = samples[res]
		arr.append([now, float(forecast[res].local)])
		while arr.size() > 2 and now - float(arr[0][0]) > 300.0:
			arr.pop_front()
	goals = generate_goals(agent, now)
	_select_and_plan(agent, now)
	_inject_ideas(agent)


func _trends(now: float) -> Dictionary:
	var out := {}
	for res in samples:
		var arr: Array = samples[res]
		if arr.size() < 2 or now - float(arr[0][0]) < 60.0:
			out[res] = 0.0
			continue
		out[res] = (float(arr[-1][1]) - float(arr[0][1])) / (float(arr[-1][0]) - float(arr[0][0])) * 60.0
	return out


## The goal hierarchy for this moment. Each goal: {key, level, label, why,
## priority, alts, parent}. Conditions are on Executive.symbolic_state.
func generate_goals(agent: Node, now: float) -> Array:
	var n: Dictionary = agent.needs.values
	var s := symbolic_state(agent)
	var out: Array = []
	var th := traits.immediate_threshold()
	var fw: Dictionary = forecast.get("water", {})
	var ff: Dictionary = forecast.get("food", {})
	var sp := traits.v("self_preservation")
	# Immediate: needs that must be met now.
	if float(n.thirst) >= th:
		out.append({"key": "quench", "level": "immediate", "label": "Quench thirst", "why": "thirst %.0f" % n.thirst,
			"priority": 100.0 + float(n.thirst), "alts": [{"thirst_ok": [">=", 1]}]})
	if float(n.hunger) >= th:
		out.append({"key": "sate", "level": "immediate", "label": "Satisfy hunger", "why": "hunger %.0f" % n.hunger,
			"priority": 100.0 + float(n.hunger), "alts": [{"hunger_ok": [">=", 1]}]})
	# Short-term: secure the next drink or meal before it is urgent.
	if str(fw.get("status", "")) == "none":
		out.append({"key": "find_water", "level": "short", "label": "Locate a water source", "why": "I know of no usable water",
			"priority": 70.0 + 0.3 * float(n.thirst), "alts": [{"know_water": [">=", 1]}]})
	if str(ff.get("status", "")) == "none":
		out.append({"key": "find_food", "level": "short", "label": "Locate food", "why": "I know of no food left",
			"priority": 68.0 + 0.3 * float(n.hunger), "alts": [{"know_food": [">=", 1]}]})
	var berry_cap := int(s.berries_cap)
	if str(ff.get("status", "")) in ["far", "short", "critical"] and int(s.berries) < mini(2, berry_cap) and int(s.know_food) > 0:
		out.append({"key": "food_reserve", "level": "short", "label": "Carry a food reserve", "why": _food_why(ff),
			"priority": 50.0 + 0.35 * float(n.hunger) + 10.0 * sp, "alts": [{"berries": [">=", mini(2, berry_cap)]}]})
	if int(s.canteen) > 0 and int(s.water) < 2 and str(fw.get("status", "")) in ["far", "short", "critical", "watch"]:
		out.append({"key": "carry_water", "level": "short", "label": "Carry water", "why": _water_why(fw),
			"priority": 48.0 + 0.3 * float(n.thirst) + 10.0 * sp, "alts": [{"water": [">=", 2]}]})
	# Medium-term: make access reliable, not just the next drink.
	var water_worry: bool = str(fw.get("status", "")) in ["short", "critical", "far"] or (str(fw.get("status", "")) == "watch" and float(fw.get("trend", 0.0)) < -0.2)
	if water_worry:
		out.append({"key": "water_reliable", "level": "medium", "label": "Establish reliable access to water", "why": _water_why(fw),
			"priority": 42.0 + (16.0 if str(fw.status) in ["short", "critical"] else 0.0) + 10.0 * sp,
			"alts": _water_alts(s)})
	var dead := int(agent.exhausted_counts().get("berry_bush", 0))
	var food_worry: bool = str(ff.get("status", "")) in ["short", "critical", "far"]
	if (food_worry or dead >= 2) and (int(s.patch) < PATCH_TARGET or food_worry):
		out.append({"key": "food_reliable", "level": "medium", "label": "Maintain food reserves", "why": _food_why(ff) if dead < 2 else "%d wild bushes have died" % dead,
			"priority": 40.0 + (14.0 if str(ff.get("status", "")) in ["short", "critical"] else 0.0) + 8.0 * sp,
			"alts": _food_alts(s)})
	# Long-term: once settled, aim for a habitat that does not depend on luck.
	var settled: bool = agent.visited_regions.size() >= 3 or agent.explored_fraction() >= 0.25
	if settled:
		var ind := traits.v("industriousness")
		var parent := {"key": "habitat", "level": "long", "label": "Develop a sustainable habitat", "why": "so that scarcity cannot corner me",
			"priority": 20.0 + 12.0 * ind, "alts": [], "children": []}
		out.append(parent)
		if not water_worry and int(s.barrel) == 0:
			out.append({"key": "water_reliable", "level": "long", "label": "Establish reliable access to water", "why": "part of a sustainable habitat",
				"priority": 22.0 + 14.0 * ind, "alts": _water_alts(s), "parent": "habitat"})
			parent.children.append("water_reliable")
		if int(s.patch) < 2 and not out.any(func(g): return g.key == "food_reliable"):
			out.append({"key": "food_reliable", "level": "long", "label": "Maintain food reserves", "why": "part of a sustainable habitat",
				"priority": 21.0 + 14.0 * ind, "alts": _food_alts(s), "parent": "habitat"})
			parent.children.append("food_reliable")
	if agent.explored_fraction() < 0.7:
		out.append({"key": "expand", "level": "long", "label": "Expand known territory", "why": "%.0f%% of the land is still unknown" % ((1.0 - agent.explored_fraction()) * 100.0),
			"priority": 16.0 + 16.0 * traits.v("curiosity"), "alts": [{"explored_more": [">=", 1]}]})
	out.sort_custom(func(a, b): return float(a.priority) > float(b.priority))
	return out


func _water_alts(s: Dictionary) -> Array:
	return [{"barrel": [">=", 1]}, {"canteen": [">=", 1], "water": [">=", 2]}, {"know_water": [">=", int(s.know_water) + 1]}, {"barrel": [">=", 1], "canteen": [">=", 1]}]


func _food_alts(s: Dictionary) -> Array:
	var alts: Array = []
	if int(s.patch) < PATCH_TARGET:
		alts.append({"patch": [">=", int(s.patch) + 1]})
	alts.append({"berries": [">=", int(s.berries_cap)]})
	alts.append({"know_food": [">=", int(s.know_food) + 1]})
	return alts


static func _water_why(f: Dictionary) -> String:
	match str(f.get("status", "")):
		"far": return "the nearest water is %.0f tiles from home" % float(f.get("nearest_home", 0))
		"short", "critical": return "water near home will run out in about %d min" % maxi(1, roundi(float(f.get("ttd_local", 0)) / 60.0))
		"watch": return "the water near home is going down"
	return "water could become scarce"


static func _food_why(f: Dictionary) -> String:
	match str(f.get("status", "")):
		"far": return "the nearest food is %.0f tiles from home" % float(f.get("nearest_home", 0))
		"short", "critical": return "the food I know of will run out in about %d min" % maxi(1, roundi(float(f.get("ttd_local", 0)) / 60.0))
	return "food could become scarce"


## Symbolic world model for the planner, derived only from beliefs.
func symbolic_state(agent: Node) -> Dictionary:
	var n: Dictionary = agent.needs.values
	var now: float = agent.world.elapsed
	var counts := {"water": 0, "food": 0, "trees": 0, "rocks": 0, "patch": 0}
	var home: Vector2i = agent.home_tile()
	for id in agent.known:
		var b: Dictionary = agent.known[id]
		# A planted bush near home counts as a food system even while it regrows.
		if str(b.get("kind", "")) == "berry_bush" and b.get("cultivated", false) and Vector2(float(b.x), float(b.y)).distance_to(Vector2(home)) <= Forecast.LOCAL_RANGE:
			counts.patch += 1
		if not b.get("available", false) or float(b.get("unreachable_until", -1.0)) > now or is_target_blocked(id, now):
			continue
		match str(b.get("kind", "")):
			"water", "rain_barrel": counts.water += 1
			"berry_bush": counts.food += 1
			"tree": counts.trees += 1
			"rock": counts.rocks += 1
	return {
		"thirst_ok": 1 if float(n.thirst) < 25.0 else 0, "hunger_ok": 1 if float(n.hunger) < 25.0 else 0,
		"water": int(agent.inventory.get("water", 0)), "water_cap": agent.carry_cap("water"),
		"berries": int(agent.inventory.get("berries", 0)), "berries_cap": agent.carry_cap("berries"),
		"canteen": 1 if agent.tools.has("canteen") else 0,
		"barrel": int(agent.built_counts.get("rain_barrel", 0)),
		"patch": counts.patch, "know_water": counts.water, "know_food": counts.food,
		"know_trees": counts.trees, "know_rocks": counts.rocks,
		"slot": str(agent.project.get("bp", "")),
		"unexplored": 1 if agent.explored_fraction() < 0.97 else 0, "explored_more": 0,
	}


## Distances (tiles) the planner uses to cost steps, from beliefs.
func _plan_context(agent: Node) -> Dictionary:
	var here: Vector2i = agent.tile()
	var now: float = agent.world.elapsed
	var dist := {"water": -1.0, "food": -1.0, "trees": -1.0, "rocks": -1.0, "home": Vector2(here).distance_to(Vector2(agent.home_tile())) * 1.25}
	var kind_key := {"water": "water", "rain_barrel": "water", "berry_bush": "food", "tree": "trees", "rock": "rocks"}
	for id in agent.known:
		var b: Dictionary = agent.known[id]
		var key := str(kind_key.get(str(b.get("kind", "")), ""))
		if key == "" or not b.get("available", false) or float(b.get("unreachable_until", -1.0)) > now or is_target_blocked(id, now):
			continue
		var d := Vector2(here).distance_to(Vector2(float(b.x), float(b.y))) * 1.25
		if float(dist[key]) < 0.0 or d < float(dist[key]):
			dist[key] = d
	var unexplored := maxf(0.05, 1.0 - agent.explored_fraction())
	return {"dist": dist, "material_weight": traits.material_weight(), "step_cost": 1.5 + traits.step_cost(),
		"search_time": minf(400.0, 45.0 / unexplored)}


func _select_and_plan(agent: Node, now: float) -> void:
	var prev_key := str(active.get("key", ""))
	var state := symbolic_state(agent)
	var ctx := _plan_context(agent)
	var opts := {"depth": traits.plan_depth(), "budget": traits.node_budget(), "alternatives": traits.alternatives()}
	# Candidate order: keep the active goal unless something beats it clearly.
	var order: Array = []
	var current: Dictionary = {}
	for g in goals:
		if str(g.key) == prev_key and str(g.level) == str(active.get("level", "")):
			current = g
	for g in goals:
		if (g.alts as Array).is_empty() or float(blocked_goals.get(str(g.key), -1.0)) > now:
			continue
		order.append(g)
	# A language model may name a goal to focus on; it is honoured like a
	# commitment, but immediate survival goals still come first.
	if not _focus.is_empty() and now < float(_focus.until):
		for g in order:
			if str(g.key) == str(_focus.key) and str(order[0].level) != "immediate":
				order.erase(g)
				order.push_front(g)
				current = {}
				break
	if not current.is_empty() and order.has(current):
		var top: Dictionary = order[0]
		var keep := now < _lock_until or float(top.priority) < float(current.priority) + traits.hysteresis()
		if str(top.level) == "immediate" and str(current.level) != "immediate":
			keep = false
		if keep:
			order.erase(current)
			order.push_front(current)
	var chosen := {}
	var result := {}
	var tries := 0
	for g in order:
		tries += 1
		if tries > 3:
			break
		opts["banned"] = _banned_for(str(g.key), now)
		var r := Planner.plan(g, state, ctx, opts)
		if r.ok and not (r.steps as Array).is_empty():
			chosen = g
			result = r
			break
		if r.ok:
			continue   # already satisfied: nothing to do for it
		blocked_goals[str(g.key)] = now + traits.cooldown(GOAL_BLOCK)
	var new_step := str((result.get("steps", []) as Array)[0]) if not result.is_empty() else ""
	if str(chosen.get("key", "")) != prev_key:
		if prev_key != "" and not goals.any(func(g): return str(g.key) == prev_key):
			stats.goals_done += 1
			_on_goal_done(agent, prev_key, now)
		_switches.append([now, str(chosen.get("key", ""))])
		while _switches.size() > 12:
			_switches.pop_front()
		_detect_oscillation(agent, now)
		if not chosen.is_empty() and str(chosen.level) != "immediate":
			_voice(agent, "goal:" + str(chosen.key), "Set myself a goal: %s, because %s. Plan: %s" % [str(chosen.label).to_lower(), chosen.why, plan_text(result)], now, 240.0)
	if new_step != step:
		_unmatched = 0
		if step != "":
			stats.replans += 1
	active = chosen
	plan = result
	step = new_step


func set_focus(key: String, now: float) -> void:
	if goals.any(func(g): return str(g.key) == key):
		_focus = {"key": key, "until": now + FOCUS_TIME}


func _banned_for(goal_key: String, now: float) -> Dictionary:
	var out := {}
	for k in bans:
		if float(bans[k].until) <= now:
			continue
		var parts := str(k).split("|")
		if parts[0] == goal_key or parts[0] == "*":
			out[parts[1]] = true
	return out


## Goal-driven projects become ideas, so the existing plan/build pipeline
## (site choice, deliveries, crafting) carries them out.
func _inject_ideas(agent: Node) -> void:
	var bp := {"craft_canteen": "canteen", "build_barrel": "rain_barrel", "plant_patch": "berry_patch"}.get(step, "") as String
	if bp == "" or not agent.project.is_empty():
		return
	for i in agent.ideas:
		if str(i.bp) == bp:
			i["goal"] = true
			return
	agent.ideas.append({"bp": bp, "priority": 20.0, "why": str(active.get("why", "it serves my goal")), "goal": true})


func plan_text(r: Dictionary) -> String:
	var steps: Array = r.get("steps", [])
	if steps.is_empty():
		return "nothing to do"
	return " → ".join(steps.map(func(s): return str(Planner.ACTIONS[s].label)))


# --- guiding deliberation --------------------------------------------------

## Removes blacklisted candidates and marks the ones that serve the plan.
## Always leaves at least one candidate (resting in place is never blocked).
func annotate(list: Array, agent: Node) -> Array:
	var now: float = agent.world.elapsed
	var out := filter_blocked(list, now)
	# While hunger or thirst is critical, an option that relieves neither would
	# be abandoned on its first frame (should_interrupt). Offering it anyway let
	# deliberation pick a shelter rest at hunger 88 again and again, so the agent
	# never recovered energy. Offer only relief while relief exists.
	var crit: Array = []
	for k in ["thirst", "hunger"]:
		if float(agent.needs.values.get(k, 0.0)) >= CRITICAL:
			crit.append(k)
	if not crit.is_empty():
		var relief := out.filter(func(c): return crit.has(_serves(c)))
		if not relief.is_empty():
			out = relief
	var proj := str(agent.project.get("bp", ""))
	var any_match := false
	var lvl := str(active.get("level", ""))
	var bonus := minf(MAX_BONUS, float(LEVEL_BONUS.get(lvl, 0.0)) * traits.goal_weight())
	for c in out:
		var b := 0.0
		if step != "" and Planner.matches(step, c, proj):
			any_match = true
			b += bonus
			c["goal"] = str(active.get("label", ""))
			c["step"] = step
			if lvl == "immediate":
				c["goal_need"] = "thirst" if str(active.key) == "quench" else "hunger"
		if not _commit.is_empty() and now < float(_commit.until) and _serves(c) == str(_commit.need):
			b += COMMIT_BONUS
		if now < _fallback_until and str(c.action) in ["explore", "search"]:
			b += FALLBACK_BONUS
		if b > 0.0:
			c["goal_bonus"] = snappedf(minf(MAX_BONUS, b), 0.1)
	if step != "":
		if any_match:
			_unmatched = 0
		else:
			_unmatched += 1
			if _unmatched >= UNMATCHED_LIMIT:
				_ban(agent, str(active.get("key", "*")), step, "no physically possible way to %s right now" % Planner.ACTIONS[step].label, now)
				_unmatched = 0
	return out


func filter_blocked(list: Array, now: float) -> Array:
	return list.filter(func(c): return str(c.action) == "rest" and str(c.target) == "self" or not is_blocked(str(c.action), str(c.target), now))


static func _serves(c: Dictionary) -> String:
	var a := str(c.get("action", ""))
	if a == "search":
		return str(c.get("need", ""))
	if a == "gather" and str(c.get("resource", "")) == "food":
		return "hunger"
	return str(SERVES.get(a, ""))


func is_blocked(action: String, target: String, now: float) -> bool:
	return is_target_blocked(target, now) or float((blacklist.get(action + "|" + target, {}) as Dictionary).get("until", -1.0)) > now


func is_target_blocked(target: String, now: float) -> bool:
	return float((blacklist.get("*|" + target, {}) as Dictionary).get("until", -1.0)) > now


# --- interrupt arbitration -------------------------------------------------

## Returns the critical need that justifies abandoning `action`, or "".
## An action that relieves *any* critical need is never abandoned for another
## critical need: drinking while starving is progress, not a mistake.
func should_interrupt(action: Dictionary, needs: Dictionary, now: float) -> String:
	if now < _hold_until or action.is_empty():
		return ""
	var critical: Array = []
	for k in ["thirst", "hunger"]:
		if float(needs.get(k, 0.0)) >= CRITICAL:
			critical.append(k)
	if critical.is_empty():
		return ""
	if critical.has(_serves(action)) or critical.has(str(action.get("goal_need", ""))):
		return ""
	critical.sort_custom(func(a, b): return float(needs[a]) > float(needs[b]))
	return critical[0]


# --- outcomes and loop monitors ------------------------------------------

## info: decision, action, target, kind, resource, need, success, code, note,
##       label, step, goal_need, tile (Vector2i), needs
func on_outcome(agent: Node, info: Dictionary) -> void:
	var now: float = agent.world.elapsed
	var ok: bool = info.get("success", false)
	var code := str(info.get("code", "ok" if ok else "failed"))
	var a := str(info.get("action", ""))
	var target := str(info.get("target", ""))
	ledger.push_front({"t": snappedf(now, 0.1), "decision": str(info.get("decision", "")), "action": a, "target": target,
		"ok": ok, "code": code, "step": str(info.get("step", ""))})
	if ledger.size() > LEDGER_CAP:
		ledger.pop_back()
	_positions.push_front([info.get("tile", Vector2i.ZERO), a, ok])
	if _positions.size() > STATIONARY_DECISIONS:
		_positions.pop_back()
	if ok:
		_on_success(agent, info, now)
	elif code == "interrupted":
		_on_interrupt(agent, info, now)
	else:
		_on_failure(agent, info, code, now)
	_detect_stall(agent, now)
	_detect_stationary(agent, now)
	_near_miss(agent, now)


func _on_success(agent: Node, info: Dictionary, now: float) -> void:
	var key := str(info.get("action", "")) + "|" + str(info.get("target", ""))
	_fails.erase(key)
	if _alert_at > 0.0 and now - _alert_at < 90.0:
		stats.recoveries += 1
		_alert_at = -1.0
		traits.develop("adaptability", 0.01, "recovered from a failing strategy", now)
	var st := str(info.get("step", ""))
	if st != "":
		_step_fails.erase(str(active.get("key", "*")) + "|" + st)


func _on_interrupt(agent: Node, info: Dictionary, now: float) -> void:
	stats.interrupts += 1
	_interrupts.append(now)
	_interrupts = _interrupts.filter(func(t): return now - float(t) <= INTERRUPT_WINDOW)
	var need := str(info.get("need", ""))
	if need != "":
		_commit = {"need": need, "until": now + 30.0}
	if _interrupts.size() >= INTERRUPT_LIMIT:
		_hold_until = now + INTERRUPT_WINDOW
		_interrupts.clear()
		_alert(agent, "interrupt_loop", "Caught myself abandoning everything I start (%d interruptions in %.0fs); I will finish what I begin" % [INTERRUPT_LIMIT, INTERRUPT_WINDOW], now)
	if str(info.get("action", "")) not in ["rest"] and float(info.get("route", 0.0)) > 10.0:
		traits.develop("risk_tolerance", -0.006, "a long errand ended with a critical need", now)


func _on_failure(agent: Node, info: Dictionary, code: String, now: float) -> void:
	var a := str(info.get("action", ""))
	var target := str(info.get("target", ""))
	var key := a + "|" + target
	var arr: Array = _fails.get(key, [])
	arr.append(now)
	arr = arr.filter(func(t): return now - float(t) <= 180.0)
	_fails[key] = arr
	var specific := code in ["depleted", "unreachable", "stuck", "no_materials", "precondition"]
	var target_wide := code in ["depleted", "unreachable", "stuck"]
	var real_target := target != "" and target not in ["self", "inventory", "canteen"]
	if real_target and (specific or arr.size() >= traits.fail_threshold()):
		var cond := "available" if code == "depleted" else ("nav" if code in ["unreachable", "stuck"] else "time")
		var bkey := ("*|" if target_wide else a + "|") + target
		var cd := traits.cooldown(float(COOLDOWN.get(code, COOLDOWN.failed)))
		blacklist[bkey] = {"until": now + cd, "code": code, "cond": cond, "why": str(info.get("note", ""))}
		stats.blacklisted += 1
		if arr.size() >= 2:
			_alert(agent, "repeated_failure", "Stopped trying to %s: it failed %d times (%s)" % [str(info.get("label", key)), arr.size(), code], now)
			traits.develop("persistence", -0.004, "learned to let go of a hopeless target", now)
			_fails.erase(key)
	var st := str(info.get("step", ""))
	if st != "":
		var skey := str(active.get("key", "*")) + "|" + st
		_step_fails[skey] = int(_step_fails.get(skey, 0)) + 1
		if int(_step_fails[skey]) >= traits.strategy_patience():
			_ban(agent, str(active.get("key", "*")), st, "%s keeps failing (%s)" % [Planner.ACTIONS[st].label if Planner.ACTIONS.has(st) else st, code], now)
			_step_fails.erase(skey)


func _ban(agent: Node, goal_key: String, st: String, why: String, now: float) -> void:
	bans[goal_key + "|" + st] = {"until": now + traits.cooldown(STRATEGY_COOLDOWN), "why": why}
	stats.bans += 1
	_alert(agent, "strategy_failed", "Gave up on one way to %s: %s; looking for another" % [str(active.get("label", "reach my goal")).to_lower(), why], now)


func _detect_stall(agent: Node, now: float) -> void:
	if ledger.size() < STALL_OUTCOMES:
		return
	for i in STALL_OUTCOMES:
		if ledger[i].ok:
			return
	if now < _fallback_until:
		return
	_fallback_until = now + 30.0
	_hold_until = -1.0
	if step != "":
		_ban(agent, str(active.get("key", "*")), step, "nothing has worked for a while", now)
	_alert(agent, "stall", "Nothing I tried has worked %d times in a row; changing approach and looking further afield" % STALL_OUTCOMES, now)


func _detect_oscillation(agent: Node, now: float) -> void:
	var recent := _switches.filter(func(s): return now - float(s[0]) <= OSCILLATION_WINDOW)
	if recent.size() < 4:
		return
	var keys := {}
	for s in recent:
		keys[str(s[1])] = true
	if keys.size() <= 2:
		_lock_until = now + 30.0 + 60.0 * traits.v("persistence")
		_switches.clear()
		_alert(agent, "oscillation", "Kept switching between two goals without finishing either; committing to one", now)


func _detect_stationary(agent: Node, now: float) -> void:
	if _positions.size() < STATIONARY_DECISIONS:
		return
	var first: Vector2i = _positions[0][0]
	for p in _positions:
		if (p[0] as Vector2i).distance_to(first) > 1.5 or str(p[1]) in ["rest", "plan", "craft", "eat", "drink", "build", "tend", "inspect", "store"] or p[2]:
			return
	_positions.clear()
	_fallback_until = now + 30.0
	_alert(agent, "stationary", "I have stood in the same place without achieving anything; moving on", now)


func _near_miss(agent: Node, now: float) -> void:
	var n: Dictionary = agent.needs.values
	if (float(n.thirst) >= 95.0 or float(n.hunger) >= 95.0) and now - _near_miss_at > 300.0:
		_near_miss_at = now
		traits.develop("self_preservation", 0.01, "came close to collapse", now)


func _on_goal_done(agent: Node, key: String, now: float) -> void:
	if key in ["water_reliable", "food_reliable", "carry_water", "food_reserve"]:
		traits.develop("planning", 0.006, "a foreseen shortage was dealt with in time", now)
	if key in ["find_water", "find_food", "expand"]:
		traits.develop("curiosity", 0.004, "exploring paid off", now)


func note_project_done(agent: Node, bp: String) -> void:
	traits.develop("industriousness", 0.006, "finished %s" % Blueprints.article(bp), agent.world.elapsed)


func _alert(agent: Node, type: String, text: String, now: float) -> void:
	stats.loops += 1
	_alert_at = now
	alerts.push_front({"t": snappedf(now, 0.1), "type": type, "text": text})
	if alerts.size() > ALERT_CAP:
		alerts.pop_back()
	if agent != null and agent.has_method("remember_kind"):
		agent.remember_kind("insight", text, "executive", type, false)


func _voice(agent: Node, key: String, text: String, now: float, gap: float) -> void:
	if now - float(_voiced.get(key, -1e9)) < gap:
		return
	_voiced[key] = now
	if agent != null and agent.has_method("remember_kind"):
		agent.remember_kind("thought", text, "goal", key)


func _expire(now: float) -> void:
	for d in [blacklist, bans, blocked_goals]:
		for k in d.keys():
			var until: float = float(d[k].until) if d[k] is Dictionary else float(d[k])
			if until <= now:
				d.erase(k)


# --- reporting and persistence --------------------------------------------

func summary() -> Dictionary:
	return {
		"goal": {"key": str(active.get("key", "")), "level": str(active.get("level", "")), "label": str(active.get("label", "")),
			"why": str(active.get("why", "")), "priority": snappedf(float(active.get("priority", 0.0)), 0.1)},
		"plan": (plan.get("steps", []) as Array).duplicate(), "plan_text": plan_text(plan), "step": step, "cost": float(plan.get("cost", 0.0)),
		"focus": str(_focus.get("key", "")),
		"considered": (plan.get("considered", []) as Array).size(),
		"goals": goals.slice(0, 6).map(func(g): return {"key": g.key, "level": g.level, "label": g.label, "priority": snappedf(float(g.priority), 0.1), "parent": str(g.get("parent", ""))}),
		"forecast": {"water": (forecast.get("water", {}) as Dictionary).get("status", "?"), "food": (forecast.get("food", {}) as Dictionary).get("status", "?")},
		"alerts": alerts.slice(0, 3), "blacklisted": blacklist.size(), "bans": bans.keys(), "stats": stats.duplicate(),
	}


func to_save() -> Dictionary:
	return {"serial": _serial, "blacklist": blacklist.duplicate(true), "bans": bans.duplicate(true), "alerts": alerts.duplicate(true),
		"stats": stats.duplicate(), "regen": regen.duplicate(), "rain_seen": rain_seen, "time_seen": time_seen,
		"active": active.duplicate(true), "ledger": ledger.slice(0, 20)}


func apply_save(d: Variant) -> void:
	if not d is Dictionary:
		return
	_serial = maxi(_serial, int(d.get("serial", 0)))
	for pair in [["blacklist", "blacklist"], ["bans", "bans"], ["regen", "regen"], ["active", "active"]]:
		var v: Variant = d.get(pair[0], {})
		set(pair[1], (v as Dictionary).duplicate(true) if v is Dictionary else {})
	# Drop malformed entries rather than trusting the file.
	for dict in [blacklist, bans]:
		for k in dict.keys():
			if not dict[k] is Dictionary or not (dict[k] as Dictionary).has("until"):
				dict.erase(k)
	for k in blacklist:
		if not blacklist[k].has("cond"):
			blacklist[k]["cond"] = "time"
	var st: Variant = d.get("stats", {})
	if st is Dictionary:
		for k in stats:
			stats[k] = int(st.get(k, stats[k]))
	var al: Variant = d.get("alerts", [])
	alerts = (al as Array).slice(0, ALERT_CAP) if al is Array else []
	var lg: Variant = d.get("ledger", [])
	ledger = (lg as Array).filter(func(e): return e is Dictionary) if lg is Array else []
	rain_seen = maxf(0.0, float(d.get("rain_seen", 0.0)))
	time_seen = maxf(rain_seen, float(d.get("time_seen", 0.0)))

class_name Planner
extends RefCounted
## Goal-oriented action planning (GOAP) over a symbolic model of the agent's
## situation, built from its beliefs (Executive.symbolic_state).
##
## A goal is a list of alternative condition sets ("formulations"): for
## example, reliable water = a rain barrel, OR a canteen with water in it, OR
## knowing one more water source. The planner runs a bounded A* search for
## each formulation (how many is set by creativity), with depth and node
## budget set by planning ability and a hard wall-clock limit, and returns the
## cheapest plan. Steps the executive has banned after repeated failure are
## skipped, so a failed strategy yields an alternative instead of a repeat.
##
## Planning never acts. Its first step is turned into a bonus on the offered
## candidates that carry it out (ACTIONS[*].matches), and deliberation still
## weighs that bonus against needs, distance and risk.

const SPEED_TILES := 150.0 / 64.0
const TIME_LIMIT_USEC := 4000
const UNREACHABLE := 1e6

## Action schema. Fields:
##   pre       conditions on the symbolic state: {key: [op, value]}, ops >= <= == free_for
##   eff       {key: ["=", v] | ["+", v] | ["-", v] | ["cap", key_of_cap]}
##   time      seconds of work at the destination
##   travel    which known-source distance applies ("water", "food", "trees", "rocks", "home", "")
##   energy    energy spent (deliberation also foresees this)
##   risk      planner cost for uncertain outcomes (exploration may find nothing)
##   materials consumed, costed by material_weight (resourcefulness)
##   tools     tools required
##   matches   which offered candidates carry the step out
##   completes / fails   human-readable completion and failure conditions,
##             checked by the executive against real outcomes
const ACTIONS := {
	"drink_source": {"label": "drink at a known water source", "pre": {"know_water": [">=", 1]}, "eff": {"thirst_ok": ["=", 1]},
		"time": 2.4, "travel": "water", "energy": 0.5, "risk": 0.0, "materials": {}, "tools": [],
		"matches": {"action": "drink", "kinds": ["water", "rain_barrel"]}, "completes": "thirst falls", "fails": "source dry, unreachable or gone"},
	"drink_carried": {"label": "drink from the canteen", "pre": {"water": [">=", 1]}, "eff": {"thirst_ok": ["=", 1], "water": ["-", 1]},
		"time": 2.4, "travel": "", "energy": 0.0, "risk": 0.0, "materials": {}, "tools": ["canteen"],
		"matches": {"action": "drink", "targets": ["canteen"]}, "completes": "thirst falls", "fails": "canteen empty"},
	"fill_canteen": {"label": "fill the canteen", "pre": {"canteen": [">=", 1], "know_water": [">=", 1]}, "eff": {"water": ["cap", "water_cap"]},
		"time": 2.0, "travel": "water", "energy": 0.5, "risk": 0.0, "materials": {}, "tools": ["canteen"],
		"matches": {"action": "fill"}, "completes": "carried water rises", "fails": "source dry or unreachable"},
	"eat_source": {"label": "eat at a known food source", "pre": {"know_food": [">=", 1]}, "eff": {"hunger_ok": ["=", 1]},
		"time": 2.2, "travel": "food", "energy": 0.5, "risk": 0.0, "materials": {}, "tools": [],
		"matches": {"action": "eat", "kinds": ["berry_bush"]}, "completes": "hunger falls", "fails": "bush depleted, unreachable or gone"},
	"eat_carried": {"label": "eat carried berries", "pre": {"berries": [">=", 1]}, "eff": {"hunger_ok": ["=", 1], "berries": ["-", 1]},
		"time": 2.2, "travel": "", "energy": 0.0, "risk": 0.0, "materials": {}, "tools": [],
		"matches": {"action": "eat", "targets": ["inventory"]}, "completes": "hunger falls", "fails": "no berries"},
	"gather_berries": {"label": "gather berries to carry", "pre": {"know_food": [">=", 1]}, "eff": {"berries": ["+", 1]},
		"time": 2.6, "travel": "food", "energy": 0.5, "risk": 0.0, "materials": {}, "tools": [],
		"matches": {"action": "gather", "resource": "food", "kinds": ["berry_bush"]}, "completes": "carried berries rise", "fails": "bush depleted or unreachable"},
	"craft_canteen": {"label": "make a canteen", "pre": {"canteen": ["<=", 0], "slot": ["free_for", "canteen"], "know_trees": [">=", 1]}, "eff": {"canteen": ["=", 1], "slot": ["=", ""]},
		"time": 5.5, "travel": "trees", "energy": 2.0, "risk": 2.0, "materials": {"wood": 2}, "tools": [],
		"matches": {"project": "canteen"}, "completes": "canteen among tools", "fails": "project abandoned or materials unreachable"},
	"build_barrel": {"label": "build a rain barrel", "pre": {"barrel": ["<=", 0], "slot": ["free_for", "rain_barrel"], "know_trees": [">=", 1], "know_rocks": [">=", 1]}, "eff": {"barrel": ["=", 1], "slot": ["=", ""]},
		"time": 18.0, "travel": "trees", "energy": 4.0, "risk": 4.0, "materials": {"wood": 4, "stone": 1}, "tools": [],
		"matches": {"project": "rain_barrel"}, "completes": "a rain barrel stands near home", "fails": "no site, project abandoned or materials unreachable"},
	"plant_patch": {"label": "plant a berry patch", "pre": {"slot": ["free_for", "berry_patch"], "know_food": [">=", 1]}, "eff": {"patch": ["+", 1], "slot": ["=", ""]},
		"time": 10.0, "travel": "food", "energy": 2.0, "risk": 3.0, "materials": {"berries": 2}, "tools": [],
		"matches": {"project": "berry_patch"}, "completes": "a cultivated bush near home", "fails": "no site or berries unreachable"},
	"explore_water": {"label": "search unexplored land for water", "pre": {"unexplored": [">=", 1]}, "eff": {"know_water": ["+", 1]},
		"time": 0.0, "travel": "search", "energy": 4.0, "risk": 10.0, "materials": {}, "tools": [],
		"matches": {"action": "search", "need": "thirst", "or_action": "explore"}, "completes": "a new water source is perceived", "fails": "land explored without finding one"},
	"explore_food": {"label": "search unexplored land for food", "pre": {"unexplored": [">=", 1]}, "eff": {"know_food": ["+", 1]},
		"time": 0.0, "travel": "search", "energy": 4.0, "risk": 10.0, "materials": {}, "tools": [],
		"matches": {"action": "search", "need": "hunger", "or_action": "explore"}, "completes": "a new food source is perceived", "fails": "land explored without finding one"},
	"explore_land": {"label": "explore unfamiliar land", "pre": {"unexplored": [">=", 1]}, "eff": {"explored_more": ["=", 1]},
		"time": 0.9, "travel": "search", "energy": 3.0, "risk": 2.0, "materials": {}, "tools": [],
		"matches": {"action": "explore"}, "completes": "more land seen", "fails": "no reachable frontier"},
}


static func _satisfied(state: Dictionary, conds: Dictionary) -> bool:
	for k in conds:
		if not _cond(state, k, conds[k]):
			return false
	return true


static func _cond(state: Dictionary, k: String, c: Array) -> bool:
	var op := str(c[0])
	if op == "free_for":
		var slot := str(state.get(k, ""))
		return slot == "" or slot == str(c[1])
	var have := float(state.get(k, 0))
	var want := float(c[1])
	match op:
		">=": return have >= want
		"<=": return have <= want
		"==": return is_equal_approx(have, want)
	return false


static func _apply(state: Dictionary, eff: Dictionary) -> Dictionary:
	var s := state.duplicate()
	for k in eff:
		var e: Array = eff[k]
		match str(e[0]):
			"=": s[k] = e[1]
			"+": s[k] = mini(int(s.get(k, 0)) + int(e[1]), int(s.get(k + "_cap", 99)))
			"-": s[k] = maxi(0, int(s.get(k, 0)) - int(e[1]))
			"cap": s[k] = int(s.get(str(e[1]), 0))
	return s


static func _key(s: Dictionary, order: Array) -> String:
	var parts: PackedStringArray = []
	for k in order:
		parts.append(str(s.get(k, "")))
	return ",".join(parts)


## Actions that can matter for `conds`: backward chaining from the goal's
## keys through effects to the preconditions of the actions that set them.
## The project slot is a gate, not a goal, so it is not chained through.
static func relevant_actions(conds: Dictionary, banned: Dictionary) -> Array:
	var keys := {}
	for k in conds:
		keys[k] = true
	var picked := {}
	var changed := true
	while changed:
		changed = false
		for name in ACTIONS:
			if picked.has(name) or banned.has(name):
				continue
			var a: Dictionary = ACTIONS[name]
			var hits := false
			for k in a.eff:
				if k != "slot" and keys.has(k):
					hits = true
			if not hits:
				continue
			picked[name] = true
			changed = true
			for k in a.pre:
				if k != "slot":
					keys[k] = true
			for t in a.tools:
				keys[t] = true
	return picked.keys()


## Cost of one step in context: work + travel + energy + risk + materials + step overhead.
## ctx: dist {water, food, trees, rocks, home, search} in tiles (or -1 unknown),
##      material_weight, step_cost, search_time
static func step_cost(name: String, ctx: Dictionary) -> float:
	var a: Dictionary = ACTIONS[name]
	var dist: Dictionary = ctx.get("dist", {})
	var travel := 0.0
	var tv := str(a.travel)
	if tv == "search":
		travel = float(ctx.get("search_time", 60.0))
	elif tv != "":
		var d := float(dist.get(tv, -1.0))
		if d < 0.0:
			return UNREACHABLE
		travel = d / SPEED_TILES
	var mat := 0.0
	for m in a.materials:
		var md := float(dist.get({"wood": "trees", "stone": "rocks", "berries": "food"}.get(m, "home"), 10.0))
		mat += float(a.materials[m]) * (2.6 + maxf(0.0, md) / SPEED_TILES * 0.5)
	return float(a.time) + travel + float(a.energy) + float(a.risk) + mat * float(ctx.get("material_weight", 1.0)) + float(ctx.get("step_cost", 1.5))


## Bounded A* for one formulation. Returns {ok, steps, cost, expanded, reason}.
static func search(start: Dictionary, conds: Dictionary, ctx: Dictionary, depth: int, budget: int, banned: Dictionary) -> Dictionary:
	if _satisfied(start, conds):
		return {"ok": true, "steps": [], "cost": 0.0, "expanded": 0, "reason": "already satisfied"}
	var t0 := Time.get_ticks_usec()
	var costs := {}
	var actions := relevant_actions(conds, banned)
	for name in actions:
		costs[name] = step_cost(name, ctx)
	# Counters an action increments get a cap two above where they start
	# unless the state names one, so the state space stays finite.
	start = start.duplicate()
	for name in actions:
		for k in ACTIONS[name].eff:
			if str(ACTIONS[name].eff[k][0]) == "+" and not start.has(k + "_cap"):
				start[k + "_cap"] = int(start.get(k, 0)) + 2
	var order := start.keys()
	order.sort()
	var open: Array = [{"s": start, "k": _key(start, order), "g": 0.0, "f": _h(start, conds), "steps": []}]
	var best_g := {open[0].k: 0.0}
	var expanded := 0
	while not open.is_empty():
		if expanded >= budget:
			return {"ok": false, "steps": [], "cost": 0.0, "expanded": expanded, "reason": "node budget exhausted"}
		if Time.get_ticks_usec() - t0 > TIME_LIMIT_USEC:
			return {"ok": false, "steps": [], "cost": 0.0, "expanded": expanded, "reason": "time limit"}
		# Pop the lowest f (small lists; a linear scan is cheaper than a heap here).
		var bi := 0
		for i in range(1, open.size()):
			if float(open[i].f) < float(open[bi].f):
				bi = i
		var node: Dictionary = open[bi]
		open.remove_at(bi)
		if _satisfied(node.s, conds):
			return {"ok": true, "steps": node.steps, "cost": snappedf(float(node.g), 0.1), "expanded": expanded, "reason": ""}
		expanded += 1
		if (node.steps as Array).size() >= depth:
			continue
		for name in costs:
			var c: float = costs[name]
			if c >= UNREACHABLE:
				continue
			var a: Dictionary = ACTIONS[name]
			if not _satisfied(node.s, a.pre):
				continue
			var tools_ok := true
			for t in a.tools:
				tools_ok = tools_ok and int(node.s.get(t, 0)) > 0
			if not tools_ok:
				continue
			var ns := _apply(node.s, a.eff)
			var k := _key(ns, order)
			if k == str(node.k):
				continue   # no effect: never plan a step that changes nothing
			var g := float(node.g) + c
			if best_g.has(k) and float(best_g[k]) <= g:
				continue
			best_g[k] = g
			var steps: Array = (node.steps as Array).duplicate()
			steps.append(name)
			open.append({"s": ns, "k": k, "g": g, "f": g + _h(ns, conds), "steps": steps})
	return {"ok": false, "steps": [], "cost": 0.0, "expanded": expanded, "reason": "no sequence of known actions reaches it"}


static func _h(s: Dictionary, conds: Dictionary) -> float:
	var n := 0
	for k in conds:
		if not _cond(s, k, conds[k]):
			n += 1
	return n * 2.0


## Plans a goal: tries up to `alternatives` formulations and returns the best.
## goal: {key, alts: [conds...]}; opts: depth, budget, alternatives, banned
## Returns {ok, steps, cost, alt, considered: [{alt, ok, cost, steps, reason}]}
static func plan(goal: Dictionary, state: Dictionary, ctx: Dictionary, opts: Dictionary) -> Dictionary:
	var alts: Array = goal.get("alts", [])
	var n := mini(alts.size(), maxi(1, int(opts.get("alternatives", 1))))
	var considered: Array = []
	var best := {}
	for i in n:
		var r := search(state, alts[i], ctx, int(opts.get("depth", 5)), int(opts.get("budget", 300)), opts.get("banned", {}))
		considered.append({"alt": i, "ok": r.ok, "cost": r.cost, "steps": r.steps, "reason": r.reason, "expanded": r.expanded})
		if r.ok and (best.is_empty() or float(r.cost) < float(best.cost)):
			best = r.duplicate()
			best["alt"] = i
	if best.is_empty():
		return {"ok": false, "steps": [], "cost": 0.0, "alt": -1, "considered": considered}
	best["considered"] = considered
	return best


## Whether an offered candidate carries out a plan step.
static func matches(step: String, c: Dictionary, project_bp: String) -> bool:
	if not ACTIONS.has(step):
		return false
	var m: Dictionary = ACTIONS[step].matches
	if m.has("project"):
		var bp := str(m.project)
		match str(c.get("action", "")):
			"plan": return str(c.get("target", "")) == "idea:" + bp
			"craft", "build": return project_bp == bp
			"gather": return project_bp == bp and c.get("plan", false) == true
		return false
	var act := str(c.get("action", ""))
	if act != str(m.get("action", "")) and act != str(m.get("or_action", "-")):
		return false
	if act == str(m.get("action", "")) and m.has("need") and str(c.get("need", "")) != str(m.need):
		return false
	if m.has("targets") and not (m.targets as Array).has(str(c.get("target", ""))):
		return false
	if m.has("kinds") and not (m.kinds as Array).has(str(c.get("kind", ""))):
		return false
	if m.has("resource") and str(c.get("resource", "")) != str(m.resource):
		return false
	return true

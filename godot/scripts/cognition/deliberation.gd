class_name Deliberation
extends RefCounted
## Critical deliberation over the candidates the agent was offered.
## Mirrors deliberate() in server/cognition.py; any change must be made in both.
##
##  1. Score every admissible candidate (LocalPolicy.score: drive x affordance
##     - distance + experience).
##  2. Examine the best SHORTLIST in depth:
##       * foresight: project every need after travel + action, scaling the
##         expected effect by how reliable the target has been;
##       * risk: would hunger or thirst pass CRITICAL before the agent could
##         get back to the nearest known source once this option is done?
##       * doubt: targets that failed before are trusted less.
##     Risk is scaled by the character's risk tolerance (traits.risk_tolerance,
##     factor 1.5 - rt, so 1.0 at the neutral 0.5).
##  3. Pick the best examined option and explain it as a chain of thoughts,
##     including the executive goal it serves (goal_bonus / goal).

const CRITICAL := 88.0
const SHORTLIST := 4
const FORESIGHT := 0.25
const DETOUR := 1.25
const SPEED_TILES := 150.0 / 64.0
const DEFAULT_RATES := {"hunger": 0.75, "thirst": 1.05, "energy": -0.35, "curiosity": 0.5, "ambition": 0.12}
const DEFAULT_EFFECTS := {"eat": {"hunger": -45.0}, "drink": {"thirst": -60.0}, "rest": {"energy": 36.0},
	"explore": {"curiosity": -18.0}, "search": {"curiosity": -18.0}, "inspect": {"curiosity": -12.0}, "gather": {"curiosity": -4.0},
	"plan": {"curiosity": -6.0, "ambition": -6.0}, "build": {"curiosity": -6.0, "ambition": -8.0}, "craft": {"curiosity": -6.0, "ambition": -20.0},
	"tend": {"ambition": -8.0}}
const KEYS := ["hunger", "thirst", "energy", "curiosity", "ambition"]


static func reliability(c: Dictionary, history: Dictionary) -> float:
	if not history.has(c.target):
		return 1.0
	return 0.25 + 0.75 * (float(history[c.target]) + 1.0) / 2.0


static func duration(c: Dictionary) -> float:
	if c.has("duration"):
		return clampf(float(c.duration), 0.0, 3600.0)
	return clampf(float(c.distance), 0.0, 1e4) / SPEED_TILES + 2.0


static func effects(c: Dictionary) -> Dictionary:
	var e: Variant = c.get("effects", null)
	if not e is Dictionary:
		e = DEFAULT_EFFECTS.get(c.action, {})
	var out := {}
	for k in KEYS:
		out[k] = clampf(float(e.get(k, 0.0)), -100.0, 100.0)
	return out


static func discomfort(p: Dictionary) -> float:
	return LocalPolicy.drive(p.hunger) + LocalPolicy.drive(p.thirst) + 0.6 * (100.0 - p.energy) + 0.2 * p.curiosity + 0.25 * p.ambition


static func label(c: Dictionary) -> String:
	var l := str(c.get("label", ""))
	return l.substr(0, 80) if l != "" else "%s %s" % [c.action, c.target]


## Returns {candidate, thoughts: Array[String], reason}.
static func risk_scale(traits: Dictionary) -> float:
	return 1.5 - clampf(float(traits.get("risk_tolerance", 0.5)), 0.0, 1.0)


static func deliberate(offered: Array, raw_needs: Dictionary, history: Dictionary, rates: Dictionary = DEFAULT_RATES, traits: Dictionary = {}) -> Dictionary:
	var rs := risk_scale(traits)
	var needs := {}
	for k in KEYS:
		needs[k] = clampf(float(raw_needs.get(k, 0.0)), 0.0, 100.0)
	var valid: Array = offered.filter(func(c): return LocalPolicy.admissible(c, needs))
	if valid.is_empty():
		valid = offered.slice(0, 1) if not offered.is_empty() else [{"action": "rest", "target": "self", "distance": 0}]
	# Rank by base score, ties broken by offer order (sort_custom is not stable).
	var ranked: Array = []
	for i in valid.size():
		ranked.append({"i": i, "c": valid[i], "s": LocalPolicy.score(valid[i], needs, history)})
	ranked.sort_custom(func(a, b): return a.s > b.s or (a.s == b.s and a.i < b.i))
	var sources := {
		"thirst": offered.filter(func(c): return c.action == "drink"),
		"hunger": offered.filter(func(c): return c.action == "eat"),
	}
	var examined: Array = []
	for r in ranked.slice(0, SHORTLIST):
		var c: Dictionary = r.c
		var t := duration(c)
		var rel := reliability(c, history)
		var eff := effects(c)
		var passive := {}
		var proj := {}
		for k in KEYS:
			passive[k] = clampf(float(needs[k]) + float(rates.get(k, DEFAULT_RATES[k])) * t, 0.0, 100.0)
			proj[k] = clampf(passive[k] + eff[k] * rel, 0.0, 100.0)
		var gain := discomfort(passive) - discomfort(proj)
		var risk := 0.0
		var notes: Array[String] = []
		for n in ["thirst", "hunger"]:
			if eff[n] < 0.0 or sources[n].is_empty():
				continue
			var back := INF
			for s in sources[n]:
				back = minf(back, Vector2(float(c.get("x", 0)), float(c.get("y", 0))).distance_to(Vector2(float(s.get("x", 0)), float(s.get("y", 0)))))
			var eta: float = proj[n] + float(rates.get(n, DEFAULT_RATES[n])) * (back * DETOUR / SPEED_TILES + 2.4)
			if eta >= CRITICAL:
				risk += 40.0 + 2.0 * (eta - CRITICAL)
				notes.append("%s would reach %.0f before I could get back to %s" % [n, minf(eta, 100.0), "water" if n == "thirst" else "food"])
		if proj.energy < 10.0 and eff.energy <= 0.0:
			risk += 25.0
			notes.append("I would be exhausted by the end")
		risk *= rs
		examined.append({"c": c, "base": r.s, "gain": gain, "risk": risk, "notes": notes, "rel": rel, "proj": proj, "t": t, "total": r.s + FORESIGHT * gain - risk})
	var best: Dictionary = examined[0]
	for e in examined.slice(1):
		if e.total > best.total:
			best = e
	var chosen: Dictionary = best.c
	var thoughts: Array[String] = []
	thoughts.append("Weighed " + "; ".join(examined.map(func(e): return "%s (%.0f)" % [label(e.c), e.base])))
	for e in examined:
		if e != best and not e.notes.is_empty():
			thoughts.append("Ruled out %s: %s" % [label(e.c), ", ".join(e.notes)])
	for e in examined:
		if e.rel < 0.75:
			thoughts.append("Doubted %s: it has let me down before (reliability %.0f%%)" % [label(e.c), e.rel * 100.0])
	var p: Dictionary = best.proj
	thoughts.append("Foresaw: after %s (~%.0fs) hunger %.0f, thirst %.0f, energy %.0f" % [label(chosen), best.t, p.hunger, p.thirst, p.energy])
	if not best.notes.is_empty():
		thoughts.append("Accepted the risk: %s (no safer option)" % ", ".join(best.notes))
	if chosen.get("plan", false) == true or chosen.action in ["plan", "build", "craft", "tend"]:
		var pn := str(chosen.get("project", ""))
		thoughts.append("This serves my project" + (": " + pn if pn != "" else ""))
	if float(chosen.get("goal_bonus", 0.0)) > 0.0 and str(chosen.get("goal", "")) != "":
		thoughts.append("This advances my goal: " + str(chosen.goal).substr(0, 80))
	thoughts.append("Decided to %s" % label(chosen))
	var reason := "%s priority %.0f x%s; distance %s; experience %+.1f; foresight %+.1f; risk -%.0f; goal +%.0f" % [
		chosen.action, LocalPolicy.candidate_urgency(chosen, needs), str(snappedf(float(chosen.get("affordance", 1.0)), 0.01)),
		chosen.distance, 9.0 * float(history.get(chosen.target, 0.0)), FORESIGHT * best.gain, best.risk, clampf(float(chosen.get("goal_bonus", 0.0)), 0.0, LocalPolicy.MAX_GOAL_BONUS)]
	return {"candidate": chosen, "thoughts": thoughts.slice(0, 8), "reason": reason}

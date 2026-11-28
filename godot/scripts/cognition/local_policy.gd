class_name LocalPolicy
extends RefCounted
## Offline decision policy. It deliberately mirrors server/cognition.py so the
## agent behaves consistently whether or not Python is reachable:
##   score = urgency(action) * affordance - 1.5 * distance + 9 * history(target)
## Eating and drinking are only considered once the need reaches 18.

const NEED_GATE := 18.0


## Survival drives escalate steeply once they pass 55, so a distant but
## necessary source eventually outweighs nearby curiosity.
static func drive(v: float) -> float:
	return v + maxf(0.0, v - 55.0) * 1.5


static func urgency(action: String, needs: Dictionary) -> float:
	match action:
		"eat": return drive(float(needs.hunger))
		"drink": return drive(float(needs.thirst))
		"rest": return 100.0 - float(needs.energy)
		"explore": return float(needs.curiosity) * 0.48 + 12.0
		"inspect": return float(needs.curiosity) * 0.6 + 8.0
		"gather": return float(needs.curiosity) * 0.15 + 4.0
	return -1000.0


## Urgency of a specific candidate. "search" is exploring in order to find
## something for an unmet need, so it borrows (most of) that need's drive.
static func candidate_urgency(c: Dictionary, needs: Dictionary) -> float:
	if c.action == "search":
		var n := str(c.get("need", ""))
		return drive(float(needs.get(n, 0.0))) * 0.8 if needs.has(n) else -1000.0
	return urgency(c.action, needs)


static func admissible(c: Dictionary, needs: Dictionary) -> bool:
	var a: String = c.action
	if a == "search":
		return candidate_urgency(c, needs) >= 30.0
	if a == "eat":
		return float(needs.hunger) >= NEED_GATE
	if a == "drink":
		return float(needs.thirst) >= NEED_GATE
	return urgency(a, needs) > -1000.0


static func score(c: Dictionary, needs: Dictionary, history: Dictionary) -> float:
	return candidate_urgency(c, needs) * float(c.get("affordance", 1.0)) - 1.5 * maxf(0.0, float(c.distance)) + 9.0 * float(history.get(c.target, 0.0))


static func choose(offered: Array, needs: Dictionary, history: Dictionary) -> Dictionary:
	var best: Dictionary = {}
	var best_score := -INF
	for c in offered:
		if not admissible(c, needs):
			continue
		var s := score(c, needs, history)
		if s > best_score:
			best = c
			best_score = s
	if best.is_empty():
		best = offered[0]
		best_score = score(best, needs, history)
	var reason := "Local policy: %s urgency %.0f, distance %s, experience %+.1f" % [best.action, candidate_urgency(best, needs), best.distance, 9.0 * float(history.get(best.target, 0.0))]
	return {"candidate": best, "reason": reason}


static func goal_for(c: Dictionary) -> String:
	match str(c.get("action", "")):
		"eat": return "Satisfy hunger"
		"drink": return "Quench thirst"
		"rest": return "Recover energy" + (" in shelter" if str(c.get("kind", "")) == "shelter" else "")
		"explore": return "Explore unfamiliar territory"
		"search": return "Search for " + ("water" if str(c.get("need", "")) == "thirst" else "food")
		"gather": return "Stockpile %s" % str(c.get("resource", "materials"))
		"inspect": return "Investigate something new"
	return "Orient"

class_name LocalPolicy
extends RefCounted
## Offline decision policy. It deliberately mirrors server/cognition.py so the
## agent behaves consistently whether or not Python is reachable:
##   score = urgency(action) * affordance - 1.5 * distance + 9 * history(target)
## Eating and drinking are only considered once the need reaches 18.

const NEED_GATE := 18.0


static func urgency(action: String, needs: Dictionary) -> float:
	match action:
		"eat": return float(needs.hunger)
		"drink": return float(needs.thirst)
		"rest": return 100.0 - float(needs.energy)
		"explore": return float(needs.curiosity) * 0.48 + 12.0
		"inspect": return float(needs.curiosity) * 0.6 + 8.0
		"gather": return float(needs.curiosity) * 0.2 + 10.0
	return -1000.0


static func admissible(c: Dictionary, needs: Dictionary) -> bool:
	var a: String = c.action
	if a == "eat":
		return float(needs.hunger) >= NEED_GATE
	if a == "drink":
		return float(needs.thirst) >= NEED_GATE
	return urgency(a, needs) > -1000.0


static func score(c: Dictionary, needs: Dictionary, history: Dictionary) -> float:
	return urgency(c.action, needs) * float(c.get("affordance", 1.0)) - 1.5 * maxf(0.0, float(c.distance)) + 9.0 * float(history.get(c.target, 0.0))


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
	var reason := "Local policy: %s urgency %.0f, distance %s, experience %+.1f" % [best.action, urgency(best.action, needs), best.distance, 9.0 * float(history.get(best.target, 0.0))]
	return {"candidate": best, "reason": reason}


static func goal_for(c: Dictionary) -> String:
	match str(c.get("action", "")):
		"eat": return "Satisfy hunger"
		"drink": return "Quench thirst"
		"rest": return "Recover energy" + (" in shelter" if str(c.get("kind", "")) == "shelter" else "")
		"explore": return "Explore unfamiliar territory"
		"gather": return "Stockpile %s" % str(c.get("resource", "materials"))
		"inspect": return "Investigate something new"
	return "Orient"

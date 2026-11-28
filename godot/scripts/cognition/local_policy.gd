class_name LocalPolicy
extends RefCounted
## Offline decision policy. It deliberately mirrors server/cognition.py so the
## agent behaves consistently whether or not Python is reachable:
##   score = urgency(action) * affordance - 1.5 * distance + 9 * history(target)
## followed by Deliberation (foresight, risk, doubt) over the best few.
## Eating and drinking are only considered once the need reaches 18; projects
## (plan/build/craft) only while survival needs are under control.

const NEED_GATE := 18.0
const PLAN_BONUS := 22.0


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
		"plan": return float(needs.curiosity) * 0.25 + 10.0
		"build": return float(needs.curiosity) * 0.1 + 28.0
		"craft": return float(needs.curiosity) * 0.1 + 26.0
	return -1000.0


## Urgency of a specific candidate. "search" is exploring in order to find
## something for an unmet need, so it borrows (most of) that need's drive.
## A "plan" adds the idea's priority; gathering what the active project still
## needs adds the commitment bonus.
static func candidate_urgency(c: Dictionary, needs: Dictionary) -> float:
	if c.action == "search":
		var n := str(c.get("need", ""))
		return drive(float(needs.get(n, 0.0))) * 0.8 if n in ["hunger", "thirst"] else -1000.0
	var u := urgency(c.action, needs)
	if c.action == "plan":
		u += clampf(float(c.get("priority", 0.0)), 0.0, 30.0)
	if c.action == "gather" and c.get("plan", false) == true:
		u += PLAN_BONUS
	return u


static func admissible(c: Dictionary, needs: Dictionary) -> bool:
	var a: String = c.action
	if a == "search":
		return candidate_urgency(c, needs) >= 30.0
	if urgency(a, needs) <= -1000.0:
		return false
	match a:
		"eat": return float(needs.hunger) >= NEED_GATE
		"drink": return float(needs.thirst) >= NEED_GATE
		"plan": return float(needs.hunger) < 60.0 and float(needs.thirst) < 60.0 and float(needs.energy) >= 30.0
		"build", "craft": return float(needs.hunger) < 75.0 and float(needs.thirst) < 75.0
	return true


static func score(c: Dictionary, needs: Dictionary, history: Dictionary) -> float:
	return candidate_urgency(c, needs) * float(c.get("affordance", 1.0)) - 1.5 * maxf(0.0, float(c.distance)) + 9.0 * float(history.get(c.target, 0.0))


## Returns {candidate, reason, thoughts}.
static func choose(offered: Array, needs: Dictionary, history: Dictionary, rates: Dictionary = Deliberation.DEFAULT_RATES) -> Dictionary:
	var d := Deliberation.deliberate(offered, needs, history, rates)
	d["reason"] = "Local policy: " + str(d.reason)
	return d


static func goal_for(c: Dictionary) -> String:
	match str(c.get("action", "")):
		"eat": return "Satisfy hunger"
		"drink": return "Quench thirst"
		"rest": return "Recover energy" + (" in shelter" if str(c.get("kind", "")) == "shelter" else (" by the fire" if str(c.get("kind", "")) == "campfire" else ""))
		"explore": return "Explore unfamiliar territory"
		"search": return "Search for " + ("water" if str(c.get("need", "")) == "thirst" else "food")
		"gather":
			if c.get("plan", false) == true:
				return "Gather %s for the %s" % [str(c.get("resource", "materials")), str(c.get("project", "project"))]
			return "Stockpile %s" % str(c.get("resource", "materials"))
		"inspect": return "Investigate something new"
		"plan": return "Plan: %s" % str(c.get("project", "a project"))
		"build": return "Build the %s" % str(c.get("project", "project"))
		"craft": return "Craft a %s" % str(c.get("project", "tool"))
	return "Orient"

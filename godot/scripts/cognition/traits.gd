class_name Traits
extends RefCounted
## Personality: bounded attributes (0..1) that change *how* the agent thinks,
## not what it knows. Every attribute feeds at least one concrete parameter
## below; nothing here is decorative.
##
##   curiosity         exploration appeal, how many frontier options are considered
##   creativity        how many alternative formulations of a goal the planner tries
##   adaptability      how quickly a failing target or strategy is dropped
##   persistence       commitment to the active goal (bonus, hysteresis, retries)
##   risk_tolerance    weight of the foreseen survival risk in deliberation
##   resourcefulness   preference for using what is carried / stored, material cost
##   patience          tolerance for long multi-step plans
##   planning          planner depth, node budget and forecast horizon
##   learning          how strongly experience updates trust and the traits themselves
##   self_preservation how early survival goals are raised
##   industriousness   appeal of building, crafting and long-term projects
##
## Development: traits drift only through `develop()`, called on defined
## experiences (see Executive). Each step is scaled by `learning`, every value
## stays in [MIN, MAX] and within DRIFT_CAP of its value at birth, so a long
## life shapes the character without letting any attribute run away.

const KEYS: Array[String] = ["curiosity", "creativity", "adaptability", "persistence", "risk_tolerance",
	"resourcefulness", "patience", "planning", "learning", "self_preservation", "industriousness"]
const DEFAULTS := {"curiosity": 0.6, "creativity": 0.55, "adaptability": 0.5, "persistence": 0.55,
	"risk_tolerance": 0.45, "resourcefulness": 0.55, "patience": 0.5, "planning": 0.55, "learning": 0.5,
	"self_preservation": 0.6, "industriousness": 0.55}
const MIN := 0.05
const MAX := 0.95
const DRIFT_CAP := 0.2
const HISTORY_CAP := 12

var values: Dictionary = DEFAULTS.duplicate()
var birth: Dictionary = DEFAULTS.duplicate()
var history: Array = []   # [{t, trait, delta, why}]


func v(k: String) -> float:
	return float(values.get(k, 0.5))


## Bounded, learning-scaled change. Returns the applied delta (0 when capped).
func develop(k: String, delta: float, why: String, t: float = 0.0) -> float:
	if not values.has(k):
		return 0.0
	var scaled := delta * (0.5 + v("learning"))
	var b := float(birth.get(k, DEFAULTS[k]))
	var lo := maxf(MIN, b - DRIFT_CAP)
	var hi := minf(MAX, b + DRIFT_CAP)
	var before := v(k)
	var after := clampf(before + scaled, lo, hi)
	values[k] = after
	var applied := after - before
	if absf(applied) > 0.0001:
		history.push_front({"t": snappedf(t, 0.1), "trait": k, "delta": snappedf(applied, 0.0001), "why": why})
		if history.size() > HISTORY_CAP:
			history.pop_back()
	return applied


# --- derived parameters (each documented, each tested) --------------------

## Frontier exploration options offered per decision: 1..3.
func frontier_count() -> int:
	return 1 + roundi(v("curiosity") * 2.0)


## Affordance multiplier for explore / inspect / search (1.0 at curiosity 0.6).
func explore_affordance() -> float:
	return 0.7 + 0.5 * v("curiosity")


## Affordance multiplier for plan / build / craft / tend (1.0 at 0.5).
func industry_affordance() -> float:
	return 0.8 + 0.4 * v("industriousness")


## Failures of one (action, target) before it is set aside: 1..4.
func fail_threshold() -> int:
	return clampi(roundi(3.5 - 2.5 * v("adaptability") + v("persistence")), 1, 4)


## Blacklist cooldowns shrink for adaptable characters (they retry sooner
## because they expect circumstances to change) and grow for rigid ones.
func cooldown(base: float) -> float:
	return base * (1.5 - v("adaptability"))


## Plan failures before a strategy is banned: persistence keeps trying longer.
func strategy_patience() -> int:
	return clampi(1 + roundi(v("persistence") * 2.0), 1, 3)


## Maximum plan length the planner explores: 3..9.
func plan_depth() -> int:
	return 3 + roundi(v("planning") * 6.0)


## Search nodes the planner may expand per goal formulation.
func node_budget() -> int:
	return 120 + int(v("planning") * 480.0)


## Alternative formulations of a goal the planner evaluates: 1..4.
func alternatives() -> int:
	return 1 + roundi(v("creativity") * 3.0)


## Multiplier on deliberation risk (1.0 at risk_tolerance 0.5).
func risk_scale() -> float:
	return 1.5 - v("risk_tolerance")


## Seconds ahead the forecast worries about (planning + self-preservation).
func forecast_horizon() -> float:
	return 180.0 + 420.0 * (0.6 * v("self_preservation") + 0.4 * v("planning"))


## Need level at which an immediate survival goal is raised (45..70).
func immediate_threshold() -> float:
	return 72.0 - 30.0 * v("self_preservation")


## Scale of the deliberation bonus for steps of the active goal.
func goal_weight() -> float:
	return 0.7 + 0.6 * v("persistence")


## Priority margin a new goal needs to displace the active one.
func hysteresis() -> float:
	return 4.0 + 14.0 * v("persistence")


## Extra planner cost per step for impatient characters.
func step_cost() -> float:
	return 3.0 * (1.0 - v("patience"))


## Planner weight on materials consumed (resourceful = thriftier).
func material_weight() -> float:
	return 1.5 - v("resourcefulness")


## Exponential-average rate at which outcomes update source trust.
func trust_rate() -> float:
	return 0.15 + 0.5 * v("learning")


func to_save() -> Dictionary:
	return {"values": values.duplicate(), "birth": birth.duplicate(), "history": history.duplicate()}


func apply_save(d: Variant) -> void:
	if not d is Dictionary:
		return
	for pair in [["values", values], ["birth", birth]]:
		var src: Variant = d.get(pair[0], {})
		if src is Dictionary:
			for k in KEYS:
				if src.has(k) and (src[k] is float or src[k] is int):
					(pair[1] as Dictionary)[k] = clampf(float(src[k]), MIN, MAX)
	# Enforce the drift cap even on edited saves.
	for k in KEYS:
		values[k] = clampf(float(values[k]), maxf(MIN, float(birth[k]) - DRIFT_CAP), minf(MAX, float(birth[k]) + DRIFT_CAP))
	var h: Variant = d.get("history", [])
	history = (h as Array).slice(0, HISTORY_CAP) if h is Array else []

class_name Progression
extends RefCounted
## The long arc of ECHO's life. Survival is only the first stage; each later
## stage is reached by making lasting things. Ambition (a need that rises
## slowly and is only satisfied by achievement) pushes the agent to dream up
## the projects the next stage still lacks.

const STAGES := [
	{"id": "surviving", "name": "Surviving", "goal": "find food, water and rest", "needs": {}},
	{"id": "settling", "name": "Settling", "goal": "make a camp with a fire and a first tool", "needs": {"campfire": 1}, "tool": true},
	{"id": "sustaining", "name": "Sustaining", "goal": "grow my own food and trees", "needs": {"berry_patch": 2, "sapling": 2}},
	{"id": "thriving", "name": "Thriving", "goal": "build a house, a store and paths", "needs": {"house": 1, "storage": 1, "path": 1}},
]


static func _meets(stage: Dictionary, built: Dictionary, tools: Dictionary) -> bool:
	for bp in stage.needs:
		if int(built.get(bp, 0)) < int(stage.needs[bp]):
			return false
	return not stage.get("tool", false) or not tools.is_empty()


## Index of the highest stage reached (stages are reached in order).
static func stage_index(built: Dictionary, tools: Dictionary) -> int:
	var i := 0
	while i + 1 < STAGES.size() and _meets(STAGES[i + 1], built, tools):
		i += 1
	return i


static func stage_name(i: int) -> String:
	return str(STAGES[clampi(i, 0, STAGES.size() - 1)].name)


## Blueprints still missing for the next stage: {bp: how many more}.
static func next_missing(built: Dictionary, tools: Dictionary) -> Dictionary:
	var i := stage_index(built, tools)
	if i + 1 >= STAGES.size():
		return {}
	var nxt: Dictionary = STAGES[i + 1]
	var out := {}
	for bp in nxt.needs:
		var left := int(nxt.needs[bp]) - int(built.get(bp, 0))
		if left > 0:
			out[bp] = left
	if nxt.get("tool", false) and tools.is_empty():
		out["axe"] = 1
	return out

class_name Blueprints
extends RefCounted
## Everything the agent can create. Data only: the agent decides *whether* to
## build (ideas from dreams, judged by deliberation), and the world decides
## *whether it physically can* (placement validation).
##
## kind:
##   structure  placed as a ConstructionSite; materials are delivered over
##              several trips, then the site is replaced by `result`
##   tool       crafted on the spot from carried materials; changes gathering
##   path       lays path tiles from home toward a frequently used place
##   bridge     spans a pond the agent keeps walking around

const ALL := {
	"campfire": {"name": "campfire", "kind": "structure", "cost": {"wood": 3, "stone": 2}, "size": [1, 1], "work": 6.0, "near": "home", "result": "campfire", "sprite": "campfire"},
	"storage": {"name": "storage cache", "kind": "structure", "cost": {"wood": 4}, "size": [1, 1], "work": 6.0, "near": "home", "result": "storage", "sprite": "storage"},
	"house": {"name": "house", "kind": "structure", "cost": {"wood": 6, "stone": 4}, "size": [2, 2], "work": 14.0, "near": "water", "result": "house", "sprite": "house"},
	"berry_patch": {"name": "berry patch", "kind": "structure", "cost": {"berries": 2}, "size": [1, 1], "work": 4.0, "near": "home", "result": "berry_bush", "sprite": "bush", "cultivated": true},
	"sapling": {"name": "sapling", "kind": "structure", "cost": {"seeds": 1}, "size": [1, 1], "work": 3.0, "near": "home", "result": "tree", "sprite": "tree", "cultivated": true, "planted": true},
	"axe": {"name": "axe", "kind": "tool", "cost": {"wood": 2, "stone": 1}, "work": 4.0},
	"pickaxe": {"name": "pickaxe", "kind": "tool", "cost": {"wood": 2, "stone": 2}, "work": 4.0},
	"basket": {"name": "basket", "kind": "tool", "cost": {"wood": 3}, "work": 4.0},
	"path": {"name": "path", "kind": "path", "cost": {"stone": 2}, "work": 6.0},
	"bridge": {"name": "bridge", "kind": "bridge", "cost": {"wood": 3, "stone": 1}, "work": 8.0},
	# Water infrastructure, chosen by the planner when water is scarce or far.
	"canteen": {"name": "canteen", "kind": "tool", "cost": {"wood": 2}, "work": 4.0},
	"rain_barrel": {"name": "rain barrel", "kind": "structure", "cost": {"wood": 4, "stone": 1}, "size": [1, 1], "work": 6.0, "near": "home", "result": "rain_barrel", "sprite": "barrel"},
}

## Seconds of work one "build" action contributes once materials are in.
const WORK_PER_ACT := 4.0
const BUILD_TIME := 4.0
const CRAFT_TIME := 4.0
const PLAN_TIME := 1.5


static func get_bp(id: String) -> Dictionary:
	return ALL.get(id, {})


static func display(id: String) -> String:
	return str(ALL.get(id, {}).get("name", id))


static func article(id: String) -> String:
	var n := display(id)
	return ("an " if n.substr(0, 1) in ["a", "e", "i", "o", "u"] else "a ") + n


static func cost_text(cost: Dictionary) -> String:
	var parts: Array = []
	for k in cost:
		parts.append("%d %s" % [int(cost[k]), k])
	return ", ".join(parts) if not parts.is_empty() else "nothing"

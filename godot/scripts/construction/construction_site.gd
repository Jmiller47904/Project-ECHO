class_name ConstructionSite
extends Interactable
## A structure being built. It blocks its footprint as the finished building
## will, accepts materials the agent carries, and then takes work. When it is
## complete the World replaces it with the finished structure. It is drawn as
## a translucent "ghost" of the result that fills in as work progresses.

var blueprint := ""
var required: Dictionary = {}
var delivered: Dictionary = {}
var work_needed := 6.0
var work_done := 0.0


func _init() -> void:
	kind = "site"
	resource_type = ""
	capacity = 0.0
	actions = ["build", "inspect"]


func configure(d: Dictionary) -> void:
	blueprint = str(d.get("blueprint", blueprint))
	var bp := Blueprints.get_bp(blueprint)
	label = "%s site" % Blueprints.display(blueprint)
	required = (bp.get("cost", {}) as Dictionary).duplicate()
	work_needed = float(bp.get("work", 6.0))
	var s: Array = bp.get("size", [1, 1])
	footprint = Vector2i(int(s[0]), int(s[1]))
	sprite_key = str(bp.get("sprite", ""))


func available() -> bool:
	return true


## Materials still missing: required - delivered.
func remaining() -> Dictionary:
	var out := {}
	for k in required:
		var left := int(required[k]) - int(delivered.get(k, 0))
		if left > 0:
			out[k] = left
	return out


func materials_complete() -> bool:
	return remaining().is_empty()


func progress() -> float:
	var total := 0
	var have := 0
	for k in required:
		total += int(required[k])
		have += mini(int(required[k]), int(delivered.get(k, 0)))
	var mat := float(have) / maxf(1.0, total)
	return 0.6 * mat + 0.4 * clampf(work_done / maxf(0.1, work_needed), 0.0, 1.0)


## Items in `inventory` this site still needs.
func takes_from(inventory: Dictionary) -> Dictionary:
	var out := {}
	var rem := remaining()
	for k in rem:
		var n := mini(int(rem[k]), int(inventory.get(k, 0)))
		if n > 0:
			out[k] = n
	return out


func can_perform(action: String, agent: Node) -> bool:
	if not supports(action):
		return false
	if action == "inspect":
		return true
	if materials_complete():
		return work_done < work_needed
	return agent != null and "inventory" in agent and not takes_from(agent.inventory).is_empty()


func perform(action: String, agent: Node) -> Dictionary:
	if not can_perform(action, agent):
		return {"success": false, "note": "Could not work on the %s: it still needs %s" % [label, Blueprints.cost_text(remaining())]}
	times_used += 1
	if action == "inspect":
		return {"success": true, "note": "Looked over the %s (%d%% done)" % [label, roundi(progress() * 100)], "effect": 1.0}
	var note := ""
	if not materials_complete():
		var given := takes_from(agent.inventory)
		for k in given:
			agent.inventory[k] = int(agent.inventory[k]) - int(given[k])
			delivered[k] = int(delivered.get(k, 0)) + int(given[k])
		note = "Delivered %s to the %s" % [Blueprints.cost_text(given), label]
		if materials_complete():
			work_done += Blueprints.WORK_PER_ACT * 0.5
	else:
		work_done += Blueprints.WORK_PER_ACT
		note = "Worked on the %s" % label
	var done := materials_complete() and work_done >= work_needed
	if not materials_complete():
		note += " (still needs %s)" % Blueprints.cost_text(remaining())
	refresh_visual()
	state_changed.emit(self)
	return {"success": true, "note": note, "effect": 1.0, "completed": done}


func describe() -> Dictionary:
	var d := super.describe()
	d["blueprint"] = blueprint
	d["remaining"] = remaining()
	d["progress"] = snappedf(progress(), 0.01)
	return d


func refresh_visual() -> void:
	if _sprite == null:
		return
	var p := progress()
	_sprite.modulate = Color(0.85, 0.9, 1.0, 0.3 + 0.55 * p)
	_sprite.scale = Vector2.ONE * (0.85 + 0.15 * p)


func to_save() -> Dictionary:
	return {"times_used": times_used, "delivered": delivered.duplicate(), "work_done": work_done}


func apply_save(d: Dictionary) -> void:
	times_used = int(d.get("times_used", 0))
	var dv: Variant = d.get("delivered", {})
	delivered = {}
	if dv is Dictionary:
		for k in dv:
			if required.has(k):
				delivered[k] = clampi(int(dv[k]), 0, int(required[k]))
	work_done = clampf(float(d.get("work_done", 0.0)), 0.0, work_needed)
	refresh_visual()

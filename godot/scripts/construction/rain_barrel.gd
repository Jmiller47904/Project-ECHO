class_name RainBarrel
extends Interactable
## A rain barrel the agent built near home. It collects rain while it rains
## (and nothing otherwise), holds CAPACITY drinks, and can be drunk from or
## used to fill a canteen. It turns the weather into a water supply that does
## not depend on walking to a pond, but only if it has rained recently.

const CAPACITY := 8.0
const RAIN_FILL := 3.0   ## drinks per minute while it rains (Forecast.BARREL_RAIN_FILL)


func _init() -> void:
	kind = "rain_barrel"
	label = "rain barrel"
	resource_type = "water"
	capacity = CAPACITY
	quantity = 0.0
	sprite_key = "barrel"
	actions = ["drink", "fill", "inspect"]


func simulate(dt: float) -> void:
	if not World.raining or quantity >= capacity:
		return
	var was := available()
	quantity = minf(capacity, quantity + dt * RAIN_FILL / 60.0)
	refresh_visual()
	if was != available():
		state_changed.emit(self)


func can_perform(action: String, agent: Node) -> bool:
	if action == "fill":
		return available() and agent != null and agent.has_method("carry_cap") and int(agent.inventory.get("water", 0)) < agent.carry_cap("water")
	return super.can_perform(action, agent)


func perform(action: String, agent: Node) -> Dictionary:
	if not can_perform(action, agent):
		return {"success": false, "note": "The rain barrel %s" % ("is empty" if not available() else "could not be used for " + action), "code": "depleted" if not available() else "precondition"}
	times_used += 1
	match action:
		"inspect":
			return {"success": true, "note": "Looked into the rain barrel (%d drinks)" % int(quantity), "effect": 1.0}
		"fill":
			var room: int = agent.carry_cap("water") - int(agent.inventory.get("water", 0))
			var n := mini(room, int(floor(quantity)))
			quantity -= n
			refresh_visual()
			state_changed.emit(self)
			return {"success": true, "note": "Filled the canteen from the rain barrel (%d drinks)" % n, "yield": {"water": n}, "effect": 1.0}
	quantity = maxf(0.0, quantity - 1.0)
	refresh_visual()
	state_changed.emit(self)
	return {"success": true, "note": "Drank rainwater from the barrel", "effect": 1.0}


func refresh_visual() -> void:
	if _sprite != null:
		_sprite.modulate = Color(0.75, 0.85, 1.0).lerp(Color.WHITE, quantity / CAPACITY)


func to_save() -> Dictionary:
	return {"times_used": times_used, "quantity": quantity}


func apply_save(d: Dictionary) -> void:
	times_used = int(d.get("times_used", 0))
	quantity = clampf(float(d.get("quantity", 0.0)), 0.0, CAPACITY)
	refresh_visual()

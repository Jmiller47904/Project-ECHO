class_name Needs
extends RefCounted
## Physiological and motivational drives on a 0..100 scale.
## Godot is authoritative over these values; Python only ever reads them.
## Rates are unchanged from v0.1 so learned behaviour stays comparable.

## ambition: the wish to make lasting progress. It rises slowly whatever the
## agent does and only achievement (building, crafting, planting, tending)
## satisfies it.
##
## health: the cost of neglect. It falls while hunger or thirst is at 100 or
## energy at 0 and slowly recovers while all three are comfortable. Low health
## slows the body (vitality) but never kills: the simulation studies recovery,
## not game over. Python receives it but it is not part of deliberation.
const KEYS: Array[String] = ["hunger", "thirst", "energy", "curiosity", "ambition", "health"]
const HARM := {"hunger": 0.4, "thirst": 0.6, "energy": 0.2}   ## health lost per second at the limit
const HEAL := 0.08
const NIGHT_FATIGUE := 1.5   ## energy drains faster when awake at night

var values: Dictionary = {"hunger": 25.0, "thirst": 30.0, "energy": 85.0, "curiosity": 55.0, "ambition": 10.0, "health": 100.0}


func tick(dt: float, moving: bool, resting: bool = false, night: bool = false) -> void:
	values.hunger = minf(100.0, values.hunger + dt * 0.75)
	values.thirst = minf(100.0, values.thirst + dt * 1.05)
	if not resting:
		values.energy = maxf(0.0, values.energy - dt * (0.7 if moving else 0.35) * (NIGHT_FATIGUE if night else 1.0))
	values.curiosity = minf(100.0, values.curiosity + dt * 0.5)
	values.ambition = minf(100.0, values.ambition + dt * 0.12)
	var harm := 0.0
	if values.hunger >= 100.0:
		harm += HARM.hunger
	if values.thirst >= 100.0:
		harm += HARM.thirst
	if values.energy <= 0.0:
		harm += HARM.energy
	if harm > 0.0:
		values.health = maxf(0.0, values.health - dt * harm)
	elif values.hunger < 70.0 and values.thirst < 70.0 and values.energy > 20.0:
		values.health = minf(100.0, values.health + dt * HEAL)


## Movement speed factor: 1.0 when healthy, 0.55 at zero health.
func vitality() -> float:
	return 0.55 + 0.45 * float(values.get("health", 100.0)) / 100.0


## Applies the effect of a completed action. `amount` scales the effect
## (e.g. resting in a shelter restores more than resting on the grass).
func satisfy(action: String, amount: float = 1.0) -> void:
	match action:
		"eat": values.hunger = maxf(0.0, values.hunger - 45.0 * amount)
		"drink": values.thirst = maxf(0.0, values.thirst - 60.0 * amount)
		"rest": values.energy = minf(100.0, values.energy + 36.0 * amount)
		"explore": values.curiosity = maxf(0.0, values.curiosity - 18.0 * amount)
		"inspect": values.curiosity = maxf(0.0, values.curiosity - 12.0 * amount)
		"gather": values.curiosity = maxf(0.0, values.curiosity - 4.0 * amount)
		"build", "craft", "plan": values.curiosity = maxf(0.0, values.curiosity - 6.0 * amount)
	match action:
		"plan": values.ambition = maxf(0.0, values.ambition - 6.0 * amount)
		"build": values.ambition = maxf(0.0, values.ambition - 8.0 * amount)
		"craft": values.ambition = maxf(0.0, values.ambition - 20.0 * amount)
		"tend": values.ambition = maxf(0.0, values.ambition - 8.0 * amount)
		"achieve": values.ambition = maxf(0.0, values.ambition - 30.0 * amount)   # finishing something lasting


func snapshot() -> Dictionary:
	return values.duplicate()


## Accepts persisted values defensively: unknown keys are ignored,
## missing keys keep their defaults, everything is clamped to 0..100.
func load_values(d: Variant) -> void:
	if not d is Dictionary:
		return
	for k in KEYS:
		if d.has(k) and (d[k] is float or d[k] is int):
			values[k] = clampf(float(d[k]), 0.0, 100.0)

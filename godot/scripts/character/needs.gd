class_name Needs
extends RefCounted
## Physiological and motivational drives on a 0..100 scale.
## Godot is authoritative over these values; Python only ever reads them.
## Rates are unchanged from v0.1 so learned behaviour stays comparable.

## ambition: the wish to make lasting progress. It rises slowly whatever the
## agent does and only achievement (building, crafting, planting, tending)
## satisfies it.
const KEYS: Array[String] = ["hunger", "thirst", "energy", "curiosity", "ambition"]
const NIGHT_FATIGUE := 1.5   ## energy drains faster when awake at night

var values: Dictionary = {"hunger": 25.0, "thirst": 30.0, "energy": 85.0, "curiosity": 55.0, "ambition": 10.0}


func tick(dt: float, moving: bool, resting: bool = false, night: bool = false) -> void:
	values.hunger = minf(100.0, values.hunger + dt * 0.75)
	values.thirst = minf(100.0, values.thirst + dt * 1.05)
	if not resting:
		values.energy = maxf(0.0, values.energy - dt * (0.7 if moving else 0.35) * (NIGHT_FATIGUE if night else 1.0))
	values.curiosity = minf(100.0, values.curiosity + dt * 0.5)
	values.ambition = minf(100.0, values.ambition + dt * 0.12)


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

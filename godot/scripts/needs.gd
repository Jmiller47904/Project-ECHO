extends RefCounted
var values: Dictionary = {"hunger":25.0,"thirst":30.0,"energy":85.0,"curiosity":55.0}
func tick(dt: float, moving: bool) -> void:
	values.hunger = minf(100, values.hunger + dt*0.75)
	values.thirst = minf(100, values.thirst + dt*1.05)
	values.energy = maxf(0, values.energy - dt*(0.7 if moving else 0.35))
	values.curiosity = minf(100, values.curiosity + dt*0.5)
func satisfy(action: String) -> void:
	match action:
		"eat": values.hunger = maxf(0, values.hunger-45)
		"drink": values.thirst = maxf(0, values.thirst-60)
		"rest": values.energy = minf(100, values.energy+36)
		"explore": values.curiosity = maxf(0, values.curiosity-18)

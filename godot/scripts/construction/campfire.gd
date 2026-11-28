class_name Campfire
extends Interactable
## A campfire built by the agent. Resting beside it restores more energy
## than resting on bare grass (less than a shelter), and the agent stays
## visible while it rests.

const REST_MULTIPLIER := 1.4
const LIGHT_RADIUS_TILES := 4.0   ## the agent sees normally this close to a fire at night

var _glow: PointLight2D


func _init() -> void:
	kind = "campfire"
	label = "campfire"
	resource_type = "warmth"
	capacity = 0.0
	sprite_key = "campfire"
	actions = ["rest", "inspect"]


func _build_visual() -> void:
	super._build_visual()
	var info := SpriteLibrary.sprite("campfire_ring")
	var ring := Sprite2D.new()
	ring.name = "Ring"
	ring.texture = info.texture
	ring.centered = false
	ring.offset = -info.anchor
	ring.z_index = -1
	add_child(ring)
	move_child(ring, 0)
	# Warm glow that matters after dark.
	_glow = PointLight2D.new()
	_glow.name = "Glow"
	var g := GradientTexture2D.new()
	g.width = 256
	g.height = 256
	g.fill = GradientTexture2D.FILL_RADIAL
	g.fill_from = Vector2(0.5, 0.5)
	g.fill_to = Vector2(1.0, 0.5)
	var grad := Gradient.new()
	grad.set_color(0, Color(1, 0.85, 0.6, 1))
	grad.set_color(1, Color(1, 0.6, 0.3, 0))
	g.gradient = grad
	_glow.texture = g
	_glow.texture_scale = 2.4
	_glow.color = Color(1.0, 0.78, 0.5)
	_glow.position = Vector2(0, -14)
	add_child(_glow)


func _process(_delta: float) -> void:
	if _glow != null:
		_glow.energy = (1.0 - World.light) * 1.3 + 0.1


func available() -> bool:
	return true


func perform(action: String, agent: Node) -> Dictionary:
	if not can_perform(action, agent):
		return {"success": false, "note": "The campfire could not be used"}
	times_used += 1
	if action == "inspect":
		return {"success": true, "note": "Watched the campfire crackle", "effect": 1.0}
	return {"success": true, "note": "Rested by the campfire", "effect": REST_MULTIPLIER}


func to_save() -> Dictionary:
	return {"times_used": times_used}


func apply_save(d: Dictionary) -> void:
	times_used = int(d.get("times_used", 0))

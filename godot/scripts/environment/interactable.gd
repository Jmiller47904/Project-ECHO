class_name Interactable
extends StaticBody2D
## Base class for every functional environmental object (trees, bushes,
## ponds, rocks, shelters). It owns the object's persistent identity and
## resource state, exposes uniform metadata to perception and cognition,
## and validates/executes the actions the agent attempts on it.
##
## Node origin convention: position is the bottom-centre of the footprint
## (the object's "feet"), which is what Y-sorting needs.

signal state_changed(obj: Interactable)

const TILE := 64

@export var object_id := ""
@export var kind := ""            ## tree | berry_bush | water | rock | shelter
@export var label := ""           ## human readable noun used in memories
@export var resource_type := ""   ## wood | food | water | stone | shelter
@export var capacity := 0.0
@export var quantity := 0.0
@export var regen_per_minute := 0.0
@export var footprint := Vector2i.ONE
@export var sprite_key := ""
@export var actions: PackedStringArray = ["inspect"]

## Wild sources are finite: `lifetime` is the total they can ever yield
## (-1 = unlimited). Once spent they never regrow. Plants an agent grew are
## `cultivated`: they never run out, but regrow at a quarter of the speed
## unless tended at least once a day.
@export var lifetime := -1.0
const NEGLECT_AFTER := 600.0      ## one day
const NEGLECT_REGEN := 0.25

var harvested := 0.0
var cultivated := false
var since_tended := 0.0
var tile_origin := Vector2i.ZERO
var placed_by_observer := false
var built := false               ## created by an agent (construction)
var region := ""
var times_used := 0
var _regen_acc := 0.0
var _sprite: Node2D


## Optional per-instance setup applied before the node enters the tree
## (e.g. a construction site's blueprint, a house variant of the shelter).
func configure(d: Dictionary) -> void:
	if d.get("cultivated", false):
		cultivated = true


func exhausted() -> bool:
	return not cultivated and lifetime > 0.0 and harvested >= lifetime


func neglected() -> bool:
	return cultivated and since_tended > NEGLECT_AFTER


func needs_tending() -> bool:
	return cultivated and since_tended > NEGLECT_AFTER * 0.5


func place(origin: Vector2i) -> void:
	tile_origin = origin
	position = Vector2(origin * TILE) + Vector2(footprint.x * TILE / 2.0, footprint.y * TILE)


func _ready() -> void:
	add_to_group("interactable")
	collision_layer = 1
	collision_mask = 0
	_build_collision()
	_build_visual()
	refresh_visual()


## Pixel rectangle that blocks movement (navigation + physics).
func blocked_rect() -> Rect2:
	return Rect2(Vector2(tile_origin * TILE), Vector2(footprint * TILE))


func tile_rect() -> Rect2i:
	return Rect2i(tile_origin, footprint)


func center() -> Vector2:
	return blocked_rect().get_center()


func center_tile() -> Vector2i:
	return tile_origin + footprint / 2


func available() -> bool:
	return quantity >= 1.0


func is_depleted() -> bool:
	return capacity > 0.0 and quantity < 1.0


## Metadata contract shared with perception, the observatory and Python.
func describe() -> Dictionary:
	var c := center_tile()
	return {
		"id": object_id, "kind": kind, "label": label, "resource": resource_type,
		"x": c.x, "y": c.y, "available": available(),
		"quantity": snappedf(quantity, 0.1), "capacity": capacity,
		"actions": Array(actions) + (["tend"] if cultivated else []), "region": region,
		"placed": placed_by_observer, "built": built,
		"exhausted": exhausted(), "cultivated": cultivated, "needs_tending": needs_tending(),
		"yield_left": maxf(0.0, lifetime - harvested) if lifetime > 0.0 and not cultivated else -1.0,
	}


func supports(action: String) -> bool:
	return actions.has(action) or (action == "tend" and cultivated)


## Feasibility as Godot sees it *now* (the agent's belief may be stale).
func can_perform(action: String, _agent: Node) -> bool:
	if not supports(action):
		return false
	if action == "inspect":
		return true
	if action == "tend":
		return cultivated
	return available()


## Executes the action. Returns {success, note, yield: {item: n}, effect: float}.
func perform(action: String, agent: Node) -> Dictionary:
	if not can_perform(action, agent):
		return {"success": false, "note": "The %s could not be used for %s" % [label, action]}
	times_used += 1
	if action == "inspect":
		return {"success": true, "note": "Inspected a %s closely" % label, "effect": 1.0}
	if action == "tend":
		var was := neglected()
		since_tended = 0.0
		refresh_visual()
		state_changed.emit(self)
		return {"success": true, "note": "Tended the %s%s" % [label, " (it had been neglected)" if was else ""], "effect": 1.0}
	quantity = maxf(0.0, quantity - 1.0)
	harvested += 1.0
	var result := _on_consumed(action)
	if exhausted():
		quantity = 0.0
		result["note"] = str(result.get("note", "")) + "; it is spent for good"
		result["exhausted"] = true
	refresh_visual()
	state_changed.emit(self)
	return result


## Override per type to describe what consuming one unit produced.
func _on_consumed(action: String) -> Dictionary:
	return {"success": true, "note": "Used a %s (%s)" % [label, action], "effect": 1.0}


## Advances regeneration. Called by the world with scaled simulation time.
func simulate(dt: float) -> void:
	if cultivated:
		since_tended += dt
	if regen_per_minute <= 0.0 or quantity >= capacity or exhausted():
		return
	var was_available := available()
	var rate := regen_per_minute * (NEGLECT_REGEN if neglected() else 1.0)
	quantity = minf(capacity, quantity + dt * rate / 60.0)
	_regen_acc += dt
	if available() != was_available or _regen_acc > 5.0:
		_regen_acc = 0.0
		refresh_visual()
		if available() != was_available:
			state_changed.emit(self)


## Walkable navigation cells immediately around the blocked footprint,
## from which the agent can interact. Recomputed on demand so they stay
## correct when the observer places new obstacles.
func interaction_cells(nav: NavGrid) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var cells := nav.cells_in_rect(blocked_rect())
	if cells.is_empty():
		return out
	var a: Vector2i = cells[0]
	var b: Vector2i = cells[cells.size() - 1]
	for y in range(a.y - 1, b.y + 2):
		for x in range(a.x - 1, b.x + 2):
			if x >= a.x and x <= b.x and y >= a.y and y <= b.y:
				continue
			var corner := (x < a.x or x > b.x) and (y < a.y or y > b.y)
			var c := Vector2i(x, y)
			if not corner and nav.walkable(c):
				out.append(c)
	return out


func to_save() -> Dictionary:
	return {"quantity": quantity, "times_used": times_used, "harvested": harvested, "cultivated": cultivated, "since_tended": since_tended}


func apply_save(d: Dictionary) -> void:
	quantity = clampf(float(d.get("quantity", quantity)), 0.0, maxf(capacity, 0.0) if capacity > 0 else 1e9)
	times_used = int(d.get("times_used", 0))
	harvested = maxf(0.0, float(d.get("harvested", 0.0)))
	cultivated = cultivated or bool(d.get("cultivated", false))
	since_tended = maxf(0.0, float(d.get("since_tended", 0.0)))
	if exhausted():
		quantity = 0.0
	refresh_visual()


# --- visuals -------------------------------------------------------------

func _build_collision() -> void:
	var shape_node := get_node_or_null("Collision") as CollisionShape2D
	if shape_node == null:
		shape_node = CollisionShape2D.new()
		shape_node.name = "Collision"
		add_child(shape_node)
	var r := blocked_rect()
	var rect := RectangleShape2D.new()
	# Inset so the physical body sits strictly inside the navigation block.
	rect.size = r.size - Vector2(8, 8)
	shape_node.shape = rect
	shape_node.position = r.get_center() - position


func _build_visual() -> void:
	if sprite_key == "":
		return
	var anim: Dictionary = SpriteLibrary.manifest().get("animations", {}).get(sprite_key, {})
	if not anim.is_empty():
		var aset := SpriteLibrary.animation_set(sprite_key)
		var a := AnimatedSprite2D.new()
		a.sprite_frames = aset.frames
		a.centered = false
		a.offset = -aset.anchor
		var names: PackedStringArray = aset.frames.get_animation_names()
		if names.size() > 0:
			a.play(names[0])
			# Desynchronise identical sprites so a forest does not sway in lockstep.
			a.frame = absi(hash(object_id)) % maxi(1, aset.frames.get_frame_count(names[0]))
		_sprite = a
	else:
		var s := Sprite2D.new()
		_sprite = s
		_apply_static(sprite_key)
	_sprite.name = "Sprite"
	add_child(_sprite)
	move_child(_sprite, 0)


func _apply_static(key: String) -> void:
	var s := _sprite as Sprite2D
	if s == null:
		return
	var info := SpriteLibrary.sprite(key)
	s.texture = info.texture
	s.centered = false
	s.region_enabled = info.region.has_area()
	if s.region_enabled:
		s.region_rect = info.region
	s.offset = -info.anchor


## Override to reflect depletion etc.
func refresh_visual() -> void:
	pass


func play_visual(anim_name: String) -> void:
	var a := _sprite as AnimatedSprite2D
	if a != null and a.sprite_frames.has_animation(anim_name) and a.animation != anim_name:
		a.play(anim_name)

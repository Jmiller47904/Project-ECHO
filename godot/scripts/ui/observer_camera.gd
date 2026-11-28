class_name ObserverCamera
extends Camera2D
## Free observer camera: WASD / arrow keys pan, mouse wheel zooms around the
## cursor, right or middle drag pans, F toggles following the agent.
## Runs on unscaled real time and keeps working while the simulation is paused.

const PAN_SPEED := 900.0
const ZOOM_MIN := 0.35
const ZOOM_MAX := 2.5

var follow := true
var _dragging := false

@onready var world: World = get_parent()


func _ready() -> void:
	make_current()
	zoom = Vector2.ONE * 0.9
	position_smoothing_enabled = false
	await get_tree().process_frame
	var size := world.layout.size * World.TILE
	limit_left = -200
	limit_top = -200
	limit_right = size.x + 600
	limit_bottom = size.y + 200
	var a := world.primary_agent()
	if a != null:
		global_position = a.global_position


func _process(delta: float) -> void:
	var real := delta / maxf(Engine.time_scale, 0.001)
	var dir := Vector2(
		Input.get_axis("ui_left", "ui_right") + float(Input.is_physical_key_pressed(KEY_D)) - float(Input.is_physical_key_pressed(KEY_A)),
		Input.get_axis("ui_up", "ui_down") + float(Input.is_physical_key_pressed(KEY_S)) - float(Input.is_physical_key_pressed(KEY_W)))
	if dir != Vector2.ZERO:
		follow = false
		global_position += dir.limit_length(1.0) * PAN_SPEED * real / zoom.x
	var a := world.primary_agent()
	if follow and a != null:
		global_position = global_position.lerp(a.global_position + Vector2(150, 0) / zoom.x, minf(1.0, real * 4.0))
	_clamp()


func _clamp() -> void:
	global_position.x = clampf(global_position.x, limit_left, limit_right)
	global_position.y = clampf(global_position.y, limit_top, limit_bottom)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			_zoom_at(1.12, event.position)
		elif event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			_zoom_at(1.0 / 1.12, event.position)
		elif event.button_index in [MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
			_dragging = event.pressed
	elif event is InputEventMouseMotion and _dragging:
		follow = false
		global_position -= event.relative / zoom.x
	elif event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_F:
		follow = not follow


func _zoom_at(factor: float, screen_pos: Vector2) -> void:
	var before := get_canvas_transform().affine_inverse() * screen_pos
	zoom = (zoom * factor).clamp(Vector2.ONE * ZOOM_MIN, Vector2.ONE * ZOOM_MAX)
	force_update_scroll()
	var after := get_canvas_transform().affine_inverse() * screen_pos
	if not follow:
		global_position += before - after

class_name ObserverTools
extends Node
## Observer interventions. The observer can place objects into the world or
## inspect them, but never commands the agent. Placed objects are registered
## with the world only; the agent learns of them solely through perception.

signal tool_changed(tool: String)
signal inspected(info: Dictionary)

const TOOLS := ["inspect", "berry_bush", "tree", "rock", "water"]
const TOOL_KEYS := {KEY_Q: "inspect", KEY_B: "berry_bush", KEY_T: "tree", KEY_R: "rock", KEY_P: "water"}

var tool := "inspect"
var hover_tile := Vector2i(-1, -1)
var hover_valid := {"ok": false, "reason": ""}
var selected: Variant = null   # Interactable or EchoAgent

@onready var world: World = get_parent()


func set_tool(t: String) -> void:
	tool = t if t in TOOLS else "inspect"
	tool_changed.emit(tool)


func world_point(screen: Vector2) -> Vector2:
	return world.get_viewport().get_canvas_transform().affine_inverse() * screen


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var p := world_point(event.position)
		hover_tile = Vector2i(floori(p.x / World.TILE), floori(p.y / World.TILE))
		if tool != "inspect":
			hover_valid = world.can_place(tool, hover_tile)
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		var p := world_point(event.position)
		if tool == "inspect":
			select_at(p)
		else:
			var t := Vector2i(floori(p.x / World.TILE), floori(p.y / World.TILE))
			var obj := world.place_object(tool, t)
			if obj != null:
				selected = obj
				inspected.emit(describe_selected())
			hover_valid = world.can_place(tool, t)
		get_viewport().set_input_as_handled()
	elif event is InputEventKey and event.pressed and not event.echo:
		if TOOL_KEYS.has(event.keycode):
			set_tool(TOOL_KEYS[event.keycode])
		elif event.keycode == KEY_ESCAPE:
			set_tool("inspect")
			selected = null
			inspected.emit({})


func select_at(p: Vector2) -> void:
	selected = null
	for a in world.agents:
		if a.global_position.distance_to(p + Vector2(0, 20)) < 36:
			selected = a
	if selected == null:
		var best := INF
		for obj in world.interactables():
			var r := obj.blocked_rect().grow(20)
			# Tall sprites (trees, shelter) are clickable above their base.
			r = r.grow_side(SIDE_TOP, 80 if obj.kind in ["tree", "shelter"] else 20)
			if r.has_point(p):
				var d := obj.center().distance_to(p)
				if d < best:
					best = d
					selected = obj
	inspected.emit(describe_selected())


func describe_selected() -> Dictionary:
	if selected == null or not is_instance_valid(selected):
		return {}
	if selected is EchoAgent:
		var a: EchoAgent = selected
		return {"title": "%s (%s)" % [a.display_name, a.agent_id], "Kind": "autonomous agent", "State": a.state,
			"Tile": "%d, %d" % [a.tile().x, a.tile().y], "Inventory": str(a.inventory), "Known objects": a.known.size()}
	var obj: Interactable = selected
	var d := obj.describe()
	var belief: Dictionary = world.primary_agent().known.get(obj.object_id, {}) if world.primary_agent() != null else {}
	var info := {"title": obj.label.capitalize(), "ID": d.id, "Kind": d.kind, "Resource": d.resource,
		"Tile": "%d, %d" % [d.x, d.y], "Region": world.layout.region_name(obj.region),
		"Actions": ", ".join(d.actions), "Available": "yes" if d.available else "no", "Times used": obj.times_used,
		"Known to agent": "yes — seen %s ago" % World.format_time(world.elapsed - float(belief.last_seen)) if belief.has("last_seen") else "not yet perceived"}
	if obj.capacity > 0:
		info["Quantity"] = "%.1f / %.0f" % [obj.quantity, obj.capacity]
		info["Regrowth"] = "%.1f / min" % obj.regen_per_minute
	if obj.placed_by_observer:
		info["Origin"] = "placed by observer"
	if obj is Shelter:
		info["Storage"] = str((obj as Shelter).storage)
	return info

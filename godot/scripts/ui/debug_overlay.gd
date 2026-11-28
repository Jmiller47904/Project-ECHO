class_name DebugOverlay
extends Node2D
## World-space research overlays, each independently toggleable:
## perception radius, navigation path, current destination, resources the
## agent has discovered (drawn from its *beliefs*, not ground truth),
## explored/visited tiles, and collision boundaries. Also draws the
## placement preview for observer tools.

const COLORS := {
	"berry_bush": Color("ff7a8a"), "water": Color("63c7e6"), "tree": Color("8fd694"),
	"rock": Color("c9ccd4"), "shelter": Color("f2c66d"),
}

var flags := {"perception": true, "path": true, "destination": true, "discovered": false, "explored": false, "collision": false}

@onready var world: World = get_parent()
var tools: ObserverTools


func _ready() -> void:
	tools = world.get_node_or_null("ObserverTools")


func toggle(flag: String) -> void:
	flags[flag] = not flags[flag]


func _process(_delta: float) -> void:
	queue_redraw()


func _view_tiles() -> Rect2i:
	var inv := get_viewport().get_canvas_transform().affine_inverse()
	var r := Rect2(inv * Vector2.ZERO, Vector2.ZERO).expand(inv * get_viewport_rect().size)
	var a := Vector2i((r.position / World.TILE).floor()) - Vector2i.ONE
	var b := Vector2i((r.end / World.TILE).ceil()) + Vector2i.ONE
	return Rect2i(a, b - a).intersection(Rect2i(Vector2i.ZERO, world.layout.size))


func _draw() -> void:
	var agent := world.primary_agent()
	if agent == null:
		return
	var view := _view_tiles()
	if flags.explored:
		for y in range(view.position.y, view.end.y):
			for x in range(view.position.x, view.end.x):
				var i := world.layout.idx(Vector2i(x, y))
				if agent.visited[i] == 1:
					draw_rect(Rect2(Vector2(x, y) * World.TILE, Vector2.ONE * World.TILE), Color(0.35, 0.95, 0.8, 0.22))
				elif agent.seen[i] == 0 and world.layout.land[i] == 1:
					draw_rect(Rect2(Vector2(x, y) * World.TILE, Vector2.ONE * World.TILE), Color(0.02, 0.05, 0.08, 0.35))
	if flags.collision:
		var vr := Rect2(Vector2(view.position * World.TILE), Vector2(view.size * World.TILE))
		for c in world.nav.blocked_cells():
			var p: Vector2 = Vector2(c) * NavGrid.CELL
			if vr.has_point(p):
				draw_rect(Rect2(p, Vector2.ONE * NavGrid.CELL), Color(1, 0.25, 0.2, 0.16))
		for obj in world.interactables():
			var cs := obj.get_node_or_null("Collision") as CollisionShape2D
			if cs != null and cs.shape is RectangleShape2D:
				var sz: Vector2 = (cs.shape as RectangleShape2D).size
				draw_rect(Rect2(obj.position + cs.position - sz / 2.0, sz), Color(1, 0.4, 0.3, 0.9), false, 1.5)
		draw_circle(agent.global_position + Vector2(0, -4), 10, Color(1, 0.9, 0.3, 0.9), false, 1.5)
	if flags.discovered:
		var font := ThemeDB.fallback_font
		for id in agent.known:
			var b: Dictionary = agent.known[id]
			var p := (Vector2(float(b.x), float(b.y)) + Vector2(0.5, 0.5)) * World.TILE
			var col: Color = COLORS.get(b.get("kind", ""), Color.WHITE)
			var filled: bool = b.get("available", true)
			draw_circle(p + Vector2(0, -40), 7, col if filled else Color(col, 0.0), filled)
			draw_circle(p + Vector2(0, -40), 7, col, false, 2.0)
			if b.get("kind", "") in ["water", "shelter"] or float(b.get("unreachable_until", -1)) > world.elapsed:
				var tag := str(b.get("label", "")) + (" (unreachable)" if float(b.get("unreachable_until", -1)) > world.elapsed else "")
				draw_string(font, p + Vector2(12, -35), tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 13, col)
	if flags.perception:
		var r := EchoAgent.PERCEPTION_TILES * World.TILE
		draw_circle(agent.global_position, r, Color(0.5, 0.95, 0.85, 0.05), true)
		draw_arc(agent.global_position, r, 0, TAU, 96, Color(0.5, 0.95, 0.85, 0.55), 2.0)
	if flags.path and agent.waypoints.size() > 0:
		var pts := PackedVector2Array([agent.global_position])
		for i in range(agent.wp_index, agent.waypoints.size()):
			pts.append(agent.waypoints[i])
		if pts.size() >= 2:
			draw_polyline(pts, Color(1, 1, 1, 0.75), 2.5)
			for i in range(1, pts.size()):
				draw_circle(pts[i], 3.5, Color(1, 1, 1, 0.8))
	if flags.destination and agent.destination != Vector2.INF:
		var d := agent.destination
		var t := float(Time.get_ticks_msec()) / 1000.0
		var rr := 14.0 + sin(t * 4.0) * 3.0
		draw_arc(d, rr, 0, TAU, 32, Color("f2c66d"), 2.5)
		draw_line(d + Vector2(-rr - 6, 0), d + Vector2(-rr + 4, 0), Color("f2c66d"), 2)
		draw_line(d + Vector2(rr - 4, 0), d + Vector2(rr + 6, 0), Color("f2c66d"), 2)
		draw_line(d + Vector2(0, -rr - 6), d + Vector2(0, -rr + 4), Color("f2c66d"), 2)
		draw_line(d + Vector2(0, rr - 4), d + Vector2(0, rr + 6), Color("f2c66d"), 2)
	if tools != null and tools.tool != "inspect" and world.layout.in_bounds(tools.hover_tile):
		var size := Vector2i(2, 2) if tools.tool == "water" else Vector2i.ONE
		var ok: bool = tools.hover_valid.get("ok", false)
		var rect := Rect2(Vector2(tools.hover_tile * World.TILE), Vector2(size * World.TILE))
		draw_rect(rect, Color(0.4, 1, 0.6, 0.25) if ok else Color(1, 0.3, 0.3, 0.25))
		draw_rect(rect, Color(0.4, 1, 0.6, 0.9) if ok else Color(1, 0.3, 0.3, 0.9), false, 2.0)
		if not ok:
			draw_string(ThemeDB.fallback_font, rect.position + Vector2(0, -8), str(tools.hover_valid.get("reason", "")), HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(1, 0.6, 0.6))
	if world.is_paused():
		pass

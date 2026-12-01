class_name NavGrid
extends RefCounted
## Pathfinding over a half-tile (32 px) grid using AStarGrid2D.
##
## Why not NavigationRegion2D? The world changes at runtime (observer places
## trees, rocks and ponds), the simulation must be deterministic for tests,
## and it must run headless. AStarGrid2D gives exact, synchronous reachability
## answers and cheap per-cell updates; the CharacterBody2D still collides
## physically, so the grid can never let the agent pass through an obstacle.
##
## Obstacles are reference counted per cell so overlapping blockers
## (e.g. a rock on a pond shore) can be added and removed independently.

const CELL := 32

var astar := AStarGrid2D.new()
var size_cells := Vector2i.ZERO
var _block_count: Dictionary = {}  # Vector2i -> int
## Increments whenever walkability changes, so remembered "unreachable"
## verdicts can be re-examined (Executive.on_nav_revision).
var revision := 0


func setup(world_size_px: Vector2i) -> void:
	size_cells = world_size_px / CELL
	astar.region = Rect2i(Vector2i.ZERO, size_cells)
	astar.cell_size = Vector2(CELL, CELL)
	astar.offset = Vector2(CELL / 2.0, CELL / 2.0)
	astar.diagonal_mode = AStarGrid2D.DIAGONAL_MODE_ONLY_IF_NO_OBSTACLES
	astar.default_compute_heuristic = AStarGrid2D.HEURISTIC_OCTILE
	astar.default_estimate_heuristic = AStarGrid2D.HEURISTIC_OCTILE
	astar.update()
	_block_count.clear()


func to_cell(p: Vector2) -> Vector2i:
	return Vector2i(floori(p.x / CELL), floori(p.y / CELL))


func cell_center(c: Vector2i) -> Vector2:
	return Vector2(c) * CELL + Vector2(CELL / 2.0, CELL / 2.0)


func in_bounds(c: Vector2i) -> bool:
	return astar.is_in_boundsv(c)


func walkable(c: Vector2i) -> bool:
	return in_bounds(c) and not astar.is_point_solid(c)


## Cells covered by a pixel rectangle (rounded outward).
func cells_in_rect(r: Rect2) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	var a := to_cell(r.position)
	var b := to_cell(r.end - Vector2(0.01, 0.01))
	for y in range(a.y, b.y + 1):
		for x in range(a.x, b.x + 1):
			var c := Vector2i(x, y)
			if in_bounds(c):
				out.append(c)
	return out


func block(cells: Array[Vector2i]) -> void:
	revision += 1
	for c in cells:
		_block_count[c] = int(_block_count.get(c, 0)) + 1
		astar.set_point_solid(c, true)


func unblock(cells: Array[Vector2i]) -> void:
	revision += 1
	for c in cells:
		var n := int(_block_count.get(c, 0)) - 1
		if n <= 0:
			_block_count.erase(c)
			astar.set_point_solid(c, false)
		else:
			_block_count[c] = n


## Movement cost multiplier (1.0 normal, lower = preferred, e.g. paths).
func set_weight(cells: Array[Vector2i], w: float) -> void:
	for c in cells:
		astar.set_point_weight_scale(c, w)


func blocked_cells() -> Array:
	return _block_count.keys()


## Nearest walkable cell to `c` within `max_r` rings, or Vector2i(-1,-1).
func nearest_walkable(c: Vector2i, max_r: int = 6) -> Vector2i:
	if walkable(c):
		return c
	for r in range(1, max_r + 1):
		var best := Vector2i(-1, -1)
		var best_d := INF
		for y in range(c.y - r, c.y + r + 1):
			for x in range(c.x - r, c.x + r + 1):
				if absi(x - c.x) != r and absi(y - c.y) != r:
					continue
				var p := Vector2i(x, y)
				if walkable(p):
					var d := Vector2(p - c).length_squared()
					if d < best_d:
						best_d = d
						best = p
		if best.x >= 0:
			return best
	return Vector2i(-1, -1)


## Grid path between two cells (inclusive) or empty when unreachable.
func cell_path(from: Vector2i, to: Vector2i) -> Array[Vector2i]:
	var out: Array[Vector2i] = []
	if not walkable(from) or not walkable(to):
		return out
	for p in astar.get_id_path(from, to):
		out.append(p)
	return out


## Path length in pixels for a cell path.
static func path_length(cells: Array[Vector2i]) -> float:
	var total := 0.0
	for i in range(1, cells.size()):
		total += Vector2(cells[i] - cells[i - 1]).length() * CELL
	return total


## World-space waypoints, with redundant points removed by line-of-sight
## string pulling so movement looks natural rather than grid-locked.
func smooth(cells: Array[Vector2i], start: Vector2, clearance: float = 12.0) -> PackedVector2Array:
	var pts := PackedVector2Array()
	if cells.is_empty():
		return pts
	var anchor := start
	var i := 0
	while i < cells.size():
		var j := cells.size() - 1
		while j > i and not line_clear(anchor, cell_center(cells[j]), clearance):
			j -= 1
		var p := cell_center(cells[j])
		pts.append(p)
		anchor = p
		i = j + 1
	return pts


## True if a body of radius `clearance` can travel straight from a to b.
func line_clear(a: Vector2, b: Vector2, clearance: float) -> bool:
	var d := b - a
	var length := d.length()
	if length < 1.0:
		return walkable(to_cell(b))
	var n := d / length
	var side := Vector2(-n.y, n.x) * clearance
	var steps := int(ceil(length / 8.0))
	for s in steps + 1:
		var p := a + d * (float(s) / steps)
		if not walkable(to_cell(p)) or not walkable(to_cell(p + side)) or not walkable(to_cell(p - side)):
			return false
	return true

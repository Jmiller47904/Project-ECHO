class_name SaveManager
extends RefCounted
## World-state persistence (JSON, format version 2).
##
## The habitat itself is regenerated deterministically from its seed, so a
## save only records what changed: per-object resource state keyed by stable
## ID, every observer-placed object, simulation time and each agent's mind
## (needs, inventory, spatial memory, journal and unacknowledged events).
## Writes are atomic (temp file then rename).

const VERSION := 2


static func capture(world: World) -> Dictionary:
	var objects := {}
	var placed: Array = []
	for obj in world.interactables():
		objects[obj.object_id] = obj.to_save()
		if obj.placed_by_observer:
			placed.append({"type": obj.kind, "id": obj.object_id, "tile": [obj.tile_origin.x, obj.tile_origin.y]})
		elif obj.built:
			var t := obj.kind
			if obj is Shelter and obj.label == "house":
				t = "house"
			var extra := {"built": true}
			if obj is ConstructionSite:
				extra["blueprint"] = obj.blueprint
			placed.append({"type": t, "id": obj.object_id, "tile": [obj.tile_origin.x, obj.tile_origin.y], "extra": extra})
	var agents: Array = []
	for a in world.agents:
		agents.append(a.to_save())
	return {
		"version": VERSION, "seed": world.layout.seed_value, "elapsed": world.elapsed,
		"placed_serial": world.placed_serial, "built_serial": world.built_serial,
		"terrain_edits": world.terrain_edits, "objects": objects, "placed": placed,
		"agents": agents, "saved_at": Time.get_datetime_string_from_system(),
	}


static func write(path: String, data: Dictionary) -> bool:
	var tmp := path + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		push_warning("Save failed: cannot open %s (%s)" % [tmp, FileAccess.get_open_error()])
		return false
	f.store_string(JSON.stringify(data))
	f.close()
	var abs_tmp := ProjectSettings.globalize_path(tmp)
	var abs_path := ProjectSettings.globalize_path(path)
	if DirAccess.rename_absolute(abs_tmp, abs_path) == OK:
		return true
	# Some platforms refuse to rename over an existing file.
	DirAccess.remove_absolute(abs_path)
	return DirAccess.rename_absolute(abs_tmp, abs_path) == OK


static func read(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var d: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return d if d is Dictionary else {}


static func apply(world: World, d: Dictionary) -> void:
	if int(d.get("version", 0)) != VERSION:
		push_warning("Unsupported save version %s; starting fresh" % d.get("version"))
		return
	var same_world := int(d.get("seed", -1)) == world.layout.seed_value
	world.elapsed = float(d.get("elapsed", 0.0))
	world.placed_serial = int(d.get("placed_serial", 0))
	world.built_serial = int(d.get("built_serial", 0))
	if same_world:
		world.apply_terrain_edits(d.get("terrain_edits", {}))
		for p in d.get("placed", []):
			if not p is Dictionary or world.get_object(str(p.get("id", ""))) != null:
				continue
			var t: Array = p.get("tile", [0, 0])
			var extra: Variant = p.get("extra", {})
			if not extra is Dictionary:
				extra = {}
			var ptype := str(p.type)
			if extra.get("built", false):
				# Only known buildable types; a site must name a structure blueprint.
				if not (World.BUILT_TYPES.has(ptype) or World.SCENES.has(ptype) or ptype == "house"):
					continue
				if ptype == "site" and Blueprints.get_bp(str(extra.get("blueprint", ""))).get("kind", "") != "structure":
					continue
			world._create_placed(ptype, str(p.id), Vector2i(int(t[0]), int(t[1])), extra)
		var states: Dictionary = d.get("objects", {})
		for id in states:
			var obj := world.get_object(id)
			if obj != null and states[id] is Dictionary:
				obj.apply_save(states[id])
	var saved_agents: Array = d.get("agents", [])
	for i in mini(saved_agents.size(), world.agents.size()):
		if saved_agents[i] is Dictionary:
			var a := world.agents[i]
			a._quiet = true
			a.apply_save(saved_agents[i])
			if not same_world:
				# Different terrain: keep identity, drives and memories,
				# but spatial knowledge no longer applies.
				a.known.clear()
				a.global_position = world.nav.cell_center(world.nav.to_cell(Vector2(world.layout.spawn_tile * World.TILE)))
			a._quiet = false


## Imports what is still meaningful from a v0.1 save: identity, drives,
## elapsed time, event serial and any events that never reached Python.
## v0.1 grid positions and resources do not map onto the new world.
static func migrate_v1(world: World, d: Dictionary) -> void:
	var a := world.primary_agent()
	if a == null:
		return
	a.agent_id = str(d.get("agent", a.agent_id))
	a.journal.agent_id = a.agent_id
	a.needs.load_values(d.get("needs", {}))
	a.journal.serial = int(d.get("serial", 0))
	world.elapsed = float(d.get("elapsed", 0.0))
	for e in d.get("events", []):
		if e is Dictionary and e.has("id"):
			var ev: Dictionary = e.duplicate()
			ev["kind"] = "outcome"
			ev["note"] = "v0.1 %s %s" % [ev.get("action", "?"), "succeeded" if ev.get("success", false) else "failed"]
			a.journal.outbox.append(ev)
	a.remember("Woke up in a larger, unfamiliar woodland (migrated from v0.1)", "migrate", "world")

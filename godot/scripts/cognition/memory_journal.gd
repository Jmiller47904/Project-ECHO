class_name MemoryJournal
extends RefCounted
## Episodic memory on the Godot side.
##
## * `outbox` holds events not yet acknowledged by the Python service. It is
##   persisted with the world save so nothing is lost while Python is offline.
## * `recent` is a short autobiographical feed for the observatory.
## * `history()` reproduces Python's experience-based target preference from
##   local outcomes so the offline fallback also learns.
##
## Event kinds: "outcome" (an attempted action and whether it succeeded) and
## "memory" (perceptual or reflective moments such as discovering a bush).
## Python only uses outcomes for preferences; memories are stored verbatim.

const OUTBOX_CAP := 900
const RECENT_CAP := 60
const HISTORY_CAP := 400

var agent_id := "echo-01"
var serial := 0
var outbox: Array = []
var recent: Array = []
var _outcomes: Array = []  # [{target, success}] bounded


func new_id() -> String:
	serial += 1
	return "%s-%d-%d" % [agent_id, int(Time.get_unix_time_from_system()), serial]


func record(kind: String, action: String, target: String, success: bool, note: String, context: Dictionary) -> Dictionary:
	var e := {
		"id": new_id(), "kind": kind, "action": action, "target": target,
		"success": success, "note": note,
		"sim_time": snappedf(float(context.get("sim_time", 0.0)), 0.01),
		"needs": context.get("needs", {}),
		"x": int(context.get("x", 0)), "y": int(context.get("y", 0)),
		"decision": str(context.get("decision", "")),   # links the event to the decision behind it
	}
	outbox.append(e)
	if outbox.size() > OUTBOX_CAP:
		# Prefer dropping the oldest perceptual memory over an outcome.
		var drop := 0
		for i in outbox.size():
			if outbox[i].get("kind", "outcome") == "memory":
				drop = i
				break
		outbox.remove_at(drop)
	recent.push_front({"text": note, "sim_time": e.sim_time, "kind": kind, "success": success, "action": action})
	if recent.size() > RECENT_CAP:
		recent.pop_back()
	if kind == "outcome":
		_outcomes.append({"target": target, "success": success})
		if _outcomes.size() > HISTORY_CAP:
			_outcomes.pop_front()
	return e


func acknowledge(ids: Array) -> void:
	if ids.is_empty():
		return
	var acked := {}
	for i in ids:
		acked[str(i)] = true
	outbox = outbox.filter(func(e): return not acked.has(str(e.get("id", ""))))


func pending_batch(limit: int = 100) -> Array:
	return outbox.slice(0, limit)


## Mean success (+1) / failure (-1) per target, as Python computes it.
func history() -> Dictionary:
	var sums := {}
	var counts := {}
	for o in _outcomes:
		var t: String = o.target
		sums[t] = float(sums.get(t, 0.0)) + (1.0 if o.success else -1.0)
		counts[t] = int(counts.get(t, 0)) + 1
	var out := {}
	for t in sums:
		out[t] = sums[t] / counts[t]
	return out


func to_save() -> Dictionary:
	return {"serial": serial, "outbox": outbox, "recent": recent, "outcomes": _outcomes}


func apply_save(d: Dictionary) -> void:
	serial = maxi(serial, int(d.get("serial", 0)))
	outbox = _array(d.get("outbox", []))
	recent = _array(d.get("recent", []))
	_outcomes = _array(d.get("outcomes", []))


static func _array(v: Variant) -> Array:
	return v if v is Array else []

class_name Forecast
extends RefCounted
## Resource forecasting from the agent's own beliefs (never from the world).
##
## For water and food it estimates, per known source:
##   * how much is there now: last seen quantity plus learned regrowth since,
##     capped at capacity and, for wild sources, at the yield the agent saw left;
##   * how sure it is: confidence decays with the age of the sighting;
##   * how much renews: the regrowth rate the agent has *observed* for that kind
##     (Executive.learn_regen) plus, for rain-fed stores, the share of time it
##     has seen rain.
## Then it compares reserves near home with physiological demand to predict
## the time until local depletion, the trend of what it has seen, and a status
## that the executive turns into goals before the need becomes critical.

const LOCAL_RANGE := 14.0     ## tiles from home that count as "near"
const FAR := 12.0             ## nearest source beyond this many tiles is "far"
const CONFIDENCE_AGE := 900.0 ## seconds for a sighting to lose ~63% of its weight
## Physiological demand in units per minute: thirst rises 1.05/s and a drink
## relieves 60; hunger rises 0.75/s and a berry relieves 45.
const DEMAND := {"water": 1.05 * 60.0 / 60.0, "food": 0.75 * 60.0 / 45.0}
const KINDS := {"water": ["water", "rain_barrel"], "food": ["berry_bush"]}
const BARREL_RAIN_FILL := 3.0 ## units per minute while it rains (RainBarrel.RAIN_FILL)


## ctx: now, here (Vector2i), home (Vector2i), beliefs (agent.known),
## carried {water, food}, regen {kind: units/min}, rain_fraction, horizon,
## trend {water, food} (units/min, from Executive samples)
static func compute(ctx: Dictionary) -> Dictionary:
	var out := {}
	for res in ["water", "food"]:
		out[res] = _resource(res, ctx)
	return out


static func _resource(res: String, ctx: Dictionary) -> Dictionary:
	var now := float(ctx.get("now", 0.0))
	var here: Vector2i = ctx.get("here", Vector2i.ZERO)
	var home: Vector2i = ctx.get("home", here)
	var beliefs: Dictionary = ctx.get("beliefs", {})
	var regen: Dictionary = ctx.get("regen", {})
	var rain := clampf(float(ctx.get("rain_fraction", 0.0)), 0.0, 1.0)
	var horizon := maxf(30.0, float(ctx.get("horizon", 300.0)))
	var carried := float((ctx.get("carried", {}) as Dictionary).get(res, 0))
	var reserve := carried
	var local := carried
	var inflow := 0.0
	var local_inflow := 0.0
	var conf_sum := 0.0
	var n := 0
	var nearest := INF
	var nearest_home := INF
	var available_now := 0
	for id in beliefs:
		var b: Dictionary = beliefs[id]
		var kind := str(b.get("kind", ""))
		if not (KINDS[res] as Array).has(kind) or b.get("exhausted", false):
			continue
		var age := maxf(0.0, now - float(b.get("last_seen", now)))
		var conf := exp(-age / CONFIDENCE_AGE)
		var cap := float(b.get("capacity", 0.0))
		var rate := float(regen.get(kind, 0.0))
		if kind == "rain_barrel":
			rate = rain * BARREL_RAIN_FILL
		var est := minf(cap if cap > 0.0 else INF, float(b.get("quantity", 0.0)) + rate * age / 60.0)
		var left := float(b.get("yield_left", -1.0))
		var renewable := left < 0.0
		# A wild source holds what it showed plus what may still regrow, up to its lifetime.
		var units := est if renewable else left
		var p := Vector2(float(b.get("x", 0)), float(b.get("y", 0)))
		var near_home := p.distance_to(Vector2(home)) <= LOCAL_RANGE
		reserve += units * conf
		if renewable:
			inflow += rate
		if near_home:
			local += units * conf
			if renewable:
				local_inflow += rate
		conf_sum += conf
		n += 1
		if est >= 1.0 and float(b.get("unreachable_until", -1.0)) <= now:
			available_now += 1
			nearest = minf(nearest, p.distance_to(Vector2(here)))
			nearest_home = minf(nearest_home, p.distance_to(Vector2(home)))
	var demand := float(DEMAND[res])
	var net_local := local_inflow - demand
	var ttd_local := INF if net_local >= 0.0 else local / -net_local * 60.0
	var net := inflow - demand
	var ttd := INF if net >= 0.0 else reserve / -net * 60.0
	var status := "secure"
	var total_ok := ttd == INF or ttd >= horizon
	if available_now == 0 and carried < 1.0:
		status = "none"
	elif total_ok and local < 1.0:
		status = "far"        # plenty exists, just none near home
	elif ttd_local < horizon * 0.5 and ttd < horizon:
		status = "critical"
	elif ttd_local < horizon:
		status = "short"
	elif nearest_home > FAR:
		status = "far"
	elif ttd_local < horizon * 3.0:
		status = "watch"
	return {
		"status": status, "reserve": snappedf(reserve, 0.1), "local": snappedf(local, 0.1),
		"inflow": snappedf(inflow, 0.01), "local_inflow": snappedf(local_inflow, 0.01), "demand": snappedf(demand, 0.01),
		"ttd": -1.0 if ttd == INF else snappedf(ttd, 1.0), "ttd_local": -1.0 if ttd_local == INF else snappedf(ttd_local, 1.0),
		"nearest": -1.0 if nearest == INF else snappedf(nearest, 0.1), "nearest_home": -1.0 if nearest_home == INF else snappedf(nearest_home, 0.1),
		"sources": n, "available": available_now, "carried": carried,
		"confidence": snappedf(conf_sum / n, 0.01) if n > 0 else 0.0,
		"trend": snappedf(float((ctx.get("trend", {}) as Dictionary).get(res, 0.0)), 0.01),
	}


## Short human-readable line for the observatory and memories.
static func describe(res: String, f: Dictionary) -> String:
	if f.is_empty():
		return "unknown"
	var ttd := float(f.get("ttd_local", -1.0))
	var when := "renewing" if ttd < 0.0 else ("~%d min near home" % maxi(1, roundi(ttd / 60.0)))
	return "%s · %.0f near home, %.0f known · %s%s" % [f.status, float(f.local), float(f.reserve), when,
		(" · nearest %.0f tiles" % float(f.nearest)) if float(f.nearest) >= 0.0 else ""]

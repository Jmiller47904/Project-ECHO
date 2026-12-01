class_name CognitionClient
extends Node
## Bridge between an agent and the external Python cognition service.
##
## Godot stays authoritative: Python receives the needs, what the agent can
## currently see, and a list of candidate actions Godot has already verified
## as reachable. Python may only choose among those candidates. A response is
## accepted only if its request_id matches, it arrived within the expiry
## window, and the (action, target) pair was actually offered; anything else
## falls back to LocalPolicy. When the service is down the client backs off
## and decides locally without blocking the agent, while the journal keeps
## queueing events for later delivery.

signal decided(candidate: Dictionary, reason: String, source: String, thoughts: Array)

const MAX_THOUGHTS := 8
const MAX_THOUGHT_LEN := 200

const DEFAULT_URL := "http://127.0.0.1:8765"
const MAX_AGE_MS := 5000
const RETRY_MS := 5000
const MEMORY_POLL_MS := 8000

var base_url := DEFAULT_URL
var enabled := true
var online := false
var status := "connecting"
var last_latency_ms := -1
var last_error := ""
var persisted: Dictionary = {}   # last GET /memory summary
var decisions_remote := 0
var decisions_local := 0

var journal: MemoryJournal
var _http: HTTPRequest
var _mem_http: HTTPRequest
var _offered: Array = []
var _needs: Dictionary = {}
var _traits: Dictionary = {}
var _request_id := ""
var _sent_at := 0
var _sent_ids: Array = []
var _pending := false
var _next_try := 0
var _next_poll := 0
var _agent_id := ""


func _ready() -> void:
	_http = HTTPRequest.new()
	_http.timeout = 2.0
	add_child(_http)
	_http.request_completed.connect(_on_response)
	_mem_http = HTTPRequest.new()
	_mem_http.timeout = 2.0
	add_child(_mem_http)
	_mem_http.request_completed.connect(_on_memory)
	if not enabled:
		status = "disabled (offline mode)"


func is_pending() -> bool:
	return _pending


func request_decision(agent_id: String, payload: Dictionary, offered: Array, needs: Dictionary) -> void:
	_agent_id = agent_id
	_offered = offered
	_needs = needs
	_traits = payload.get("traits", {})
	_request_id = journal.new_id()
	if not enabled or Time.get_ticks_msec() < _next_try:
		_fallback("offline")
		return
	var events := journal.pending_batch(100)
	_sent_ids = events.map(func(e): return e.id)
	var body := payload.duplicate()
	body["agent"] = agent_id
	body["request_id"] = _request_id
	body["candidates"] = offered
	body["events"] = events
	_sent_at = Time.get_ticks_msec()
	_pending = true
	var err := _http.request(base_url + "/observe", ["Content-Type: application/json"], HTTPClient.METHOD_POST, JSON.stringify(body))
	if err != OK:
		_pending = false
		_mark_offline("request error %s" % err)
		_fallback("offline")


func _on_response(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	_pending = false
	var data: Variant = JSON.parse_string(body.get_string_from_utf8())
	if result != HTTPRequest.RESULT_SUCCESS or code != 200 or not data is Dictionary:
		_mark_offline("HTTP result %s status %s" % [result, code])
		_fallback("offline")
		return
	online = true
	status = "online"
	last_error = ""
	last_latency_ms = Time.get_ticks_msec() - _sent_at
	journal.acknowledge(data.get("ack", []))
	if Time.get_ticks_msec() >= _next_poll:
		poll_memory()
	if str(data.get("request_id", "")) != _request_id or last_latency_ms > MAX_AGE_MS:
		_fallback("stale response")
		return
	for c in _offered:
		if c.action == data.get("action") and c.target == data.get("target"):
			decisions_remote += 1
			decided.emit(c, str(data.get("reason", "External decision")), "python", sanitize_thoughts(data.get("thoughts", [])))
			return
	_fallback("rejected unoffered action %s/%s" % [data.get("action"), data.get("target")])


func _mark_offline(why: String) -> void:
	online = false
	status = "offline - local fallback"
	last_error = why
	_next_try = Time.get_ticks_msec() + RETRY_MS


## Abandons a pending request and decides locally (the agent's watchdog calls
## this when a reply is overdue). A late reply is then ignored: its request id
## no longer matches once the next decision starts, and the agent only accepts
## a decision while it is still thinking.
func force_local(why: String) -> void:
	if _pending:
		_http.cancel_request()
		_pending = false
		_mark_offline(why)
	_fallback(why)


func _fallback(why: String) -> void:
	decisions_local += 1
	var pick := LocalPolicy.choose(_offered, _needs, journal.history(), Deliberation.DEFAULT_RATES, _traits)
	var reason: String = pick.reason
	if why != "offline":
		reason += " (%s)" % why
	decided.emit(pick.candidate, reason, "local", pick.thoughts)


## Thoughts from Python are display text only: keep at most MAX_THOUGHTS
## strings, each truncated, and drop anything that is not a string.
static func sanitize_thoughts(v: Variant) -> Array:
	var out: Array = []
	if not v is Array:
		return out
	for t in v:
		if t is String and out.size() < MAX_THOUGHTS:
			out.append((t as String).substr(0, MAX_THOUGHT_LEN))
	return out


func poll_memory() -> void:
	if not enabled or _mem_http.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		return
	_next_poll = Time.get_ticks_msec() + MEMORY_POLL_MS
	_mem_http.request(base_url + "/memory?agent=" + _agent_id.uri_encode())


func _on_memory(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		return
	var data: Variant = JSON.parse_string(body.get_string_from_utf8())
	if data is Dictionary:
		persisted = data

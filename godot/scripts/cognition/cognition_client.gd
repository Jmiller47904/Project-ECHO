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
##
## Language-model mode (v0.4): when the service reports that an LLM decides
## (GET /health or the `mode` of a reply), the world is held still while a
## decision is pending, timeouts are long enough for a model to think, and
## the LLM may also name a goal to focus on (`last_focus`) and reflect on
## experience when ECHO dreams (request_reflection -> `reflected`). This node
## runs while the tree is paused, so its watchdog works during the hold.

signal decided(candidate: Dictionary, reason: String, source: String, thoughts: Array)
signal reflected(result: Dictionary)

const MAX_THOUGHTS := 8
const MAX_THOUGHT_LEN := 200

const DEFAULT_URL := "http://127.0.0.1:8765"
const MAX_AGE_MS := 5000
const LLM_MAX_AGE_MS := 90000     ## a model may think for a while; the world is paused meanwhile
const LLM_TIMEOUT_S := 90.0
const FORMULA_TIMEOUT_S := 2.0
const RETRY_MS := 5000
const MEMORY_POLL_MS := 8000
const HEALTH_POLL_MS := 15000

var base_url := DEFAULT_URL
var enabled := true
var online := false
var status := "connecting"
var last_latency_ms := -1
var last_error := ""
var persisted: Dictionary = {}   # last GET /memory summary
var decisions_remote := 0
var decisions_local := 0
## Language model: whether the service decides with one, and which.
var llm_mode := false
var llm_info: Dictionary = {}    # {provider, model}
var decisions_llm := 0
var llm_fallbacks := 0
var last_focus := ""             # goal key the model asked to focus on (last decision)
var thinking := false            # a decision is pending and the world is held
## Called with true/false to hold the world while a model decides (set by the agent).
var hold_world: Callable

var journal: MemoryJournal
var _http: HTTPRequest
var _mem_http: HTTPRequest
var _health_http: HTTPRequest
var _reflect_http: HTTPRequest
var _offered: Array = []
var _needs: Dictionary = {}
var _traits: Dictionary = {}
var _request_id := ""
var _sent_at := 0
var _sent_ids: Array = []
var _pending := false
var _next_try := 0
var _next_poll := 0
var _next_health := 0
var _agent_id := ""
var _think_limit_ms := 4000


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_http = _make_http(FORMULA_TIMEOUT_S, _on_response)
	_mem_http = _make_http(2.0, _on_memory)
	_health_http = _make_http(2.0, _on_health)
	_reflect_http = _make_http(LLM_TIMEOUT_S, _on_reflection)
	if not enabled:
		status = "disabled (offline mode)"
	else:
		probe_health()


func _make_http(timeout: float, cb: Callable) -> HTTPRequest:
	var h := HTTPRequest.new()
	h.timeout = timeout
	h.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(h)
	h.request_completed.connect(cb)
	return h


## Real-time watchdog: runs even while the world is held for a model.
func _process(_delta: float) -> void:
	if _pending and Time.get_ticks_msec() - _sent_at > _think_limit_ms:
		force_local("decision timed out")
	if enabled and Time.get_ticks_msec() >= _next_health:
		probe_health()


func is_pending() -> bool:
	return _pending


## Real milliseconds a decision may take before the local policy decides.
func think_limit_ms() -> int:
	return (LLM_MAX_AGE_MS if llm_mode else 4000)


func probe_health() -> void:
	_next_health = Time.get_ticks_msec() + HEALTH_POLL_MS
	if _health_http.get_http_client_status() == HTTPClient.STATUS_DISCONNECTED:
		_health_http.request(base_url + "/health")


func _on_health(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		return
	var data: Variant = JSON.parse_string(body.get_string_from_utf8())
	if data is Dictionary:
		_set_llm(str(data.get("mode", "")) == "llm", data.get("llm", null))


func _set_llm(on: bool, info: Variant) -> void:
	llm_mode = on
	llm_info = info if info is Dictionary else {}
	_http.timeout = LLM_TIMEOUT_S if on else FORMULA_TIMEOUT_S


func request_decision(agent_id: String, payload: Dictionary, offered: Array, needs: Dictionary) -> void:
	_agent_id = agent_id
	_offered = offered
	_needs = needs
	_traits = payload.get("traits", {})
	_request_id = journal.new_id()
	last_focus = ""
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
	_think_limit_ms = think_limit_ms()
	_pending = true
	if llm_mode:
		_hold(true)
	var err := _http.request(base_url + "/observe", ["Content-Type: application/json"], HTTPClient.METHOD_POST, JSON.stringify(body))
	if err != OK:
		_pending = false
		_hold(false)
		_mark_offline("request error %s" % err)
		_fallback("offline")


func _hold(on: bool) -> void:
	thinking = on
	if hold_world.is_valid():
		hold_world.call(on)


func _on_response(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if not _pending:
		return   # abandoned by the watchdog; ignore the late reply
	_pending = false
	_hold(false)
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
	var mode := str(data.get("mode", "formula"))
	_set_llm(mode in ["llm", "fallback"], data.get("llm", llm_info) if mode == "llm" else llm_info)
	if Time.get_ticks_msec() >= _next_poll:
		poll_memory()
	if str(data.get("request_id", "")) != _request_id or last_latency_ms > (LLM_MAX_AGE_MS if llm_mode else MAX_AGE_MS):
		_fallback("stale response")
		return
	for c in _offered:
		if c.action == data.get("action") and c.target == data.get("target"):
			decisions_remote += 1
			if mode == "llm":
				decisions_llm += 1
				last_focus = str(data.get("focus", ""))
			elif mode == "fallback":
				llm_fallbacks += 1
			decided.emit(c, str(data.get("reason", "External decision")), _source_name(mode), sanitize_thoughts(data.get("thoughts", [])))
			return
	_fallback("rejected unoffered action %s/%s" % [data.get("action"), data.get("target")])


func _source_name(mode: String) -> String:
	if mode == "llm":
		return "%s (%s)" % [str(llm_info.get("provider", "llm")), str(llm_info.get("model", ""))]
	return "python (formula fallback)" if mode == "fallback" else "python"


func _mark_offline(why: String) -> void:
	online = false
	status = "offline - local fallback"
	last_error = why
	_next_try = Time.get_ticks_msec() + RETRY_MS


## Abandons a pending request and decides locally (called by the watchdog
## when a reply is overdue). A late reply is then ignored.
func force_local(why: String) -> void:
	if _pending:
		_http.cancel_request()
		_pending = false
		_hold(false)
		_mark_offline(why)
	_fallback(why)


func _fallback(why: String) -> void:
	decisions_local += 1
	var pick := LocalPolicy.choose(_offered, _needs, journal.history(), Deliberation.DEFAULT_RATES, _traits)
	var reason: String = pick.reason
	if why != "offline":
		reason += " (%s)" % why
	decided.emit(pick.candidate, reason, "local", pick.thoughts)


## Asks the language model to reflect on recent experience (at dream time).
## Asynchronous: the world keeps running; `reflected` fires with
## {dream, insights, ideas} if and when an answer arrives.
func request_reflection(agent_id: String, payload: Dictionary) -> bool:
	if not enabled or not llm_mode or not online or _reflect_http.get_http_client_status() != HTTPClient.STATUS_DISCONNECTED:
		return false
	var body := payload.duplicate()
	body["agent"] = agent_id
	body["request_id"] = journal.new_id()
	return _reflect_http.request(base_url + "/reflect", ["Content-Type: application/json"], HTTPClient.METHOD_POST, JSON.stringify(body)) == OK


func _on_reflection(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	if result != HTTPRequest.RESULT_SUCCESS or code != 200:
		return
	var data: Variant = JSON.parse_string(body.get_string_from_utf8())
	if data is Dictionary and str(data.get("mode", "")) == "llm":
		reflected.emit(data)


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

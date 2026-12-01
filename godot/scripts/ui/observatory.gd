class_name Observatory
extends CanvasLayer
## Research observatory: a read-only view into the agent's internal state
## plus the observer's instruments (time control, placement tools, overlays,
## snapshots). Nothing here can command the agent.

const W := 372
const C_BG := Color("0d1a1c")
const C_PANEL := Color("13252a")
const C_LINE := Color("24434a")
const C_TEXT := Color("d7e6e2")
const C_MUTED := Color("7f9c97")
const C_ACCENT := Color("7fe0c4")
const C_WARN := Color("f2c66d")
const C_BAD := Color("ef7a66")
const NEED_COLORS := {"hunger": Color("f29e6d"), "thirst": Color("63c7e6"), "energy": Color("b9e07f"), "curiosity": Color("c9a2f2"), "ambition": Color("f2d36d"), "health": Color("e07f9b")}
const STATUS_COLORS := {"secure": "#7fe0c4", "watch": "#b8cfca", "far": "#f2c66d", "short": "#f2c66d", "critical": "#ef7a66", "none": "#ef7a66"}
const SPEEDS := [0.5, 1.0, 2.0, 4.0, 8.0]
const OVERLAY_LABELS := {"perception": "Perception", "path": "Path", "destination": "Destination", "discovered": "Discovered", "explored": "Explored", "collision": "Collision"}
const TOOL_LABELS := {"inspect": "Inspect  Q", "berry_bush": "Berry bush  B", "tree": "Tree  T", "rock": "Rock  R", "water": "Pond  P"}

var world: World
var tools: ObserverTools
var overlay: DebugOverlay
var camera: ObserverCamera

var _labels: Dictionary = {}
var _bars: Dictionary = {}
var _bar_values: Dictionary = {}
var _memories: RichTextLabel
var _thoughts: RichTextLabel
var _executive: RichTextLabel
var _inspector: PanelContainer
var _inspector_text: RichTextLabel
var _pause_btn: Button
var _follow_btn: Button
var _speed_btns: Dictionary = {}
var _tool_btns: Dictionary = {}
var _overlay_btns: Dictionary = {}
var _toast: Label
var _toast_until := 0
var _refresh := 0.0


func _ready() -> void:
	# Keep the instruments live while the world is held for a thinking model.
	process_mode = Node.PROCESS_MODE_ALWAYS
	world = get_parent() as World
	tools = world.get_node("ObserverTools")
	overlay = world.get_node("DebugOverlay")
	camera = world.get_node("ObserverCamera")
	_build()
	tools.tool_changed.connect(func(_t): _sync_buttons())
	tools.inspected.connect(_show_inspector)
	world.saved.connect(func(p): if p == World.SNAPSHOT_PATH: _flash("Snapshot saved"))
	_sync_buttons()


# --- construction --------------------------------------------------------

func _style(bg: Color, border: Color = Color.TRANSPARENT, left_border := 0) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.border_width_left = left_border
	s.content_margin_left = 14
	s.content_margin_right = 14
	s.content_margin_top = 10
	s.content_margin_bottom = 10
	return s


func _label(text: String, size := 13, col := C_TEXT) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", col)
	l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return l


func _header(parent: Container, text: String) -> void:
	var l := _label(" ".join(text.to_upper().split("")), 10, C_MUTED)
	l.autowrap_mode = TextServer.AUTOWRAP_OFF
	parent.add_child(l)


func _kv(parent: Container, key: String, id: String) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	var k := _label(key, 12, C_MUTED)
	k.custom_minimum_size.x = 92
	k.autowrap_mode = TextServer.AUTOWRAP_OFF
	var v := _label("—", 12, C_TEXT)
	v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(k)
	row.add_child(v)
	parent.add_child(row)
	_labels[id] = v


func _section(parent: Container, title: String) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 5)
	_header(box, title)
	parent.add_child(box)
	var sep := HSeparator.new()
	sep.add_theme_stylebox_override("separator", _line_style())
	parent.add_child(sep)
	return box


func _line_style() -> StyleBoxLine:
	var s := StyleBoxLine.new()
	s.color = C_LINE
	s.thickness = 1
	return s


func _build() -> void:
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# Right-hand instrument panel.
	var panel := PanelContainer.new()
	panel.anchor_left = 1.0
	panel.anchor_right = 1.0
	panel.anchor_bottom = 1.0
	panel.offset_left = -W
	panel.add_theme_stylebox_override("panel", _style(Color(C_BG, 0.94), C_ACCENT, 2))
	root.add_child(panel)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)
	var col := VBoxContainer.new()
	col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	col.add_theme_constant_override("separation", 10)
	scroll.add_child(col)

	var title := _label("PROJECT ECHO", 18, C_ACCENT)
	col.add_child(title)
	col.add_child(_label("Artificial life observatory · v%s" % ProjectSettings.get_setting("application/config/version", "?"), 11, C_MUTED))
	var sep := HSeparator.new()
	sep.add_theme_stylebox_override("separator", _line_style())
	col.add_child(sep)

	var s := _section(col, "Subject")
	_kv(s, "Name", "name")
	_kv(s, "Identity", "id")
	_kv(s, "Sim time", "time")
	_kv(s, "Inventory", "inventory")

	s = _section(col, "Physiology")
	for k in Needs.KEYS:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		var name_l := _label(k.capitalize(), 12, C_MUTED)
		name_l.custom_minimum_size.x = 70
		var bar := ProgressBar.new()
		bar.show_percentage = false
		bar.custom_minimum_size = Vector2(0, 10)
		bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		var bg := StyleBoxFlat.new()
		bg.bg_color = C_PANEL
		var fg := StyleBoxFlat.new()
		fg.bg_color = NEED_COLORS[k]
		bar.add_theme_stylebox_override("background", bg)
		bar.add_theme_stylebox_override("fill", fg)
		var val := _label("0", 12, C_TEXT)
		val.custom_minimum_size.x = 30
		val.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		row.add_child(name_l)
		row.add_child(bar)
		row.add_child(val)
		s.add_child(row)
		_bars[k] = bar
		_bar_values[k] = val

	s = _section(col, "Cognition")
	_kv(s, "Action", "action")
	_kv(s, "Goal", "goal")
	_kv(s, "Destination", "dest")
	_kv(s, "Decided by", "source")
	_kv(s, "Animation", "anim")
	var why := _label("—", 12, C_TEXT)
	why.add_theme_color_override("font_color", Color("b8cfca"))
	s.add_child(_label("Reasoning", 12, C_MUTED))
	s.add_child(why)
	_labels["reason"] = why
	s.add_child(_label("Train of thought", 12, C_MUTED))
	_thoughts = RichTextLabel.new()
	_thoughts.bbcode_enabled = true
	_thoughts.fit_content = true
	_thoughts.scroll_active = false
	_thoughts.add_theme_font_size_override("normal_font_size", 12)
	_thoughts.add_theme_color_override("default_color", Color("b8cfca"))
	s.add_child(_thoughts)

	s = _section(col, "Executive")
	_kv(s, "Strategy", "strategy")
	_kv(s, "Plan", "plan")
	_kv(s, "Water", "fc_water")
	_kv(s, "Food", "fc_food")
	_kv(s, "Safeguards", "guards")
	s.add_child(_label("Goal hierarchy · alerts", 12, C_MUTED))
	_executive = RichTextLabel.new()
	_executive.bbcode_enabled = true
	_executive.fit_content = true
	_executive.scroll_active = false
	_executive.add_theme_font_size_override("normal_font_size", 12)
	_executive.add_theme_color_override("default_color", Color("b8cfca"))
	s.add_child(_executive)
	_kv(s, "Traits", "traits")

	s = _section(col, "Knowledge")
	_kv(s, "Resources", "known")
	_kv(s, "Explored", "explored")
	_kv(s, "Regions", "regions")

	s = _section(col, "Making")
	_kv(s, "Stage", "stage")
	_kv(s, "Project", "project")
	_kv(s, "Ideas", "ideas")
	_kv(s, "Tools", "tools")
	_kv(s, "Built", "built")
	_kv(s, "Last dream", "dream")

	s = _section(col, "Recent memories")
	_memories = RichTextLabel.new()
	_memories.bbcode_enabled = true
	_memories.fit_content = true
	_memories.scroll_active = false
	_memories.add_theme_font_size_override("normal_font_size", 12)
	_memories.add_theme_color_override("default_color", C_TEXT)
	s.add_child(_memories)

	s = _section(col, "Systems")
	_kv(s, "Cognition", "python")
	_kv(s, "Decisions", "decisions")
	_kv(s, "SQLite", "sqlite")
	_kv(s, "Outbox", "outbox")
	_kv(s, "World save", "save")
	_kv(s, "Art", "art")

	# Bottom instrument bar.
	var bar_panel := PanelContainer.new()
	bar_panel.anchor_top = 1.0
	bar_panel.anchor_bottom = 1.0
	bar_panel.anchor_right = 1.0
	bar_panel.offset_right = -W
	bar_panel.offset_top = -50
	bar_panel.add_theme_stylebox_override("panel", _style(Color(C_BG, 0.9)))
	root.add_child(bar_panel)
	var hb := HFlowContainer.new()
	hb.add_theme_constant_override("h_separation", 4)
	bar_panel.add_child(hb)
	_pause_btn = _button(hb, "Pause  Space", func(): world.set_paused(not world.is_paused()); _sync_buttons())
	for sp in SPEEDS:
		_speed_btns[sp] = _button(hb, "%sx" % (str(sp) if sp < 1 else str(int(sp))), func(): world.set_speed(sp); _sync_buttons())
	_follow_btn = _button(hb, "Follow  F", func(): camera.follow = not camera.follow; _sync_buttons())
	_spacer(hb)
	for t in ObserverTools.TOOLS:
		_tool_btns[t] = _button(hb, TOOL_LABELS[t], func(): tools.set_tool(t))
	_spacer(hb)
	_button(hb, "Save  F5", func(): world.save_snapshot())
	_button(hb, "Restore  F9", func(): world.restore_snapshot())

	# Overlay toggles, top-left.
	var ov := PanelContainer.new()
	ov.position = Vector2(12, 12)
	ov.add_theme_stylebox_override("panel", _style(Color(C_BG, 0.85)))
	root.add_child(ov)
	var ovb := VBoxContainer.new()
	ovb.add_theme_constant_override("separation", 2)
	ov.add_child(ovb)
	_header(ovb, "Overlays")
	for f in overlay.flags.keys():
		var cb := CheckBox.new()
		cb.text = OVERLAY_LABELS[f]
		cb.add_theme_font_size_override("font_size", 12)
		cb.add_theme_color_override("font_color", C_TEXT)
		cb.toggled.connect(func(on): overlay.flags[f] = on)
		ovb.add_child(cb)
		_overlay_btns[f] = cb

	# Inspector card, below overlays.
	_inspector = PanelContainer.new()
	_inspector.position = Vector2(12, 250)
	_inspector.custom_minimum_size = Vector2(300, 0)
	_inspector.add_theme_stylebox_override("panel", _style(Color(C_PANEL, 0.95), C_WARN, 2))
	_inspector.visible = false
	root.add_child(_inspector)
	_inspector_text = RichTextLabel.new()
	_inspector_text.bbcode_enabled = true
	_inspector_text.fit_content = true
	_inspector_text.scroll_active = false
	_inspector_text.custom_minimum_size = Vector2(280, 0)
	_inspector_text.add_theme_font_size_override("normal_font_size", 12)
	_inspector.add_child(_inspector_text)

	_toast = _label("", 14, C_ACCENT)
	_toast.anchor_left = 0.5
	_toast.anchor_right = 0.5
	_toast.offset_left = -300
	_toast.offset_right = 300 - W
	_toast.offset_top = 14
	_toast.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	root.add_child(_toast)


func _button(parent: Container, text: String, cb: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.focus_mode = Control.FOCUS_NONE
	b.add_theme_font_size_override("font_size", 12)
	var normal := _style(C_PANEL)
	normal.content_margin_top = 5
	normal.content_margin_bottom = 5
	normal.content_margin_left = 9
	normal.content_margin_right = 9
	var hover := normal.duplicate() as StyleBoxFlat
	hover.bg_color = C_LINE
	var pressed := normal.duplicate() as StyleBoxFlat
	pressed.bg_color = Color(C_ACCENT, 0.25)
	pressed.border_color = C_ACCENT
	pressed.border_width_bottom = 2
	b.add_theme_stylebox_override("normal", normal)
	b.add_theme_stylebox_override("hover", hover)
	b.add_theme_stylebox_override("pressed", pressed)
	b.add_theme_stylebox_override("hover_pressed", pressed)
	b.add_theme_color_override("font_color", C_TEXT)
	b.toggle_mode = true
	b.pressed.connect(cb)
	parent.add_child(b)
	return b


func _spacer(parent: Container) -> void:
	var c := Control.new()
	c.custom_minimum_size.x = 10
	parent.add_child(c)


func _sync_buttons() -> void:
	_pause_btn.set_pressed_no_signal(world.is_paused())
	_pause_btn.text = "Resume  Space" if world.is_paused() else "Pause  Space"
	for sp in _speed_btns:
		_speed_btns[sp].set_pressed_no_signal(is_equal_approx(world.speed, sp))
	_follow_btn.set_pressed_no_signal(camera.follow)
	for t in _tool_btns:
		_tool_btns[t].set_pressed_no_signal(tools.tool == t)
	for f in _overlay_btns:
		_overlay_btns[f].set_pressed_no_signal(overlay.flags[f])


# --- input ---------------------------------------------------------------

func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventKey and event.pressed and not event.echo):
		return
	match event.keycode:
		KEY_SPACE: world.set_paused(not world.is_paused())
		KEY_1: world.set_speed(0.5)
		KEY_2: world.set_speed(1.0)
		KEY_3: world.set_speed(2.0)
		KEY_4: world.set_speed(4.0)
		KEY_5: world.set_speed(8.0)
		KEY_F5: world.save_snapshot()
		KEY_F9: world.restore_snapshot()
		_: return
	_sync_buttons()


func _flash(text: String) -> void:
	_toast.text = text
	_toast_until = Time.get_ticks_msec() + 2500


func _show_inspector(info: Dictionary) -> void:
	_inspector.visible = not info.is_empty()
	if info.is_empty():
		return
	var t := "[b][color=#f2c66d]%s[/color][/b]\n" % info.get("title", "")
	for k in info:
		if k != "title":
			t += "[color=#7f9c97]%s[/color]  %s\n" % [k, str(info[k])]
	_inspector_text.text = t.strip_edges()


# --- refresh -------------------------------------------------------------

func _process(delta: float) -> void:
	_toast.visible = Time.get_ticks_msec() < _toast_until
	_refresh -= delta / maxf(Engine.time_scale, 0.001)
	if _refresh > 0.0:
		return
	_refresh = 0.2
	var a := world.primary_agent()
	if a == null:
		return
	_put("name", a.display_name)
	_put("id", a.agent_id)
	_put("time", "%s  ·  %s  ·  %sx%s" % [world.clock_text(), World.format_time(world.elapsed), world.speed, "  ·  PAUSED" if world.is_paused() else ""])
	_put("inventory", "berries %d · wood %d · stone %d · seeds %d%s" % [a.inventory.berries, a.inventory.wood, a.inventory.stone, a.inventory.seeds,
		(" · water %d/%d" % [a.inventory.water, a.carry_cap("water")]) if a.tools.has("canteen") else ""])
	for k in Needs.KEYS:
		var v := float(a.needs.values[k])
		_bars[k].value = v
		_bar_values[k].text = "%.0f" % v
	var act := str(a.action.get("action", "deliberating" if a.state == "thinking" else "idle"))
	var target := str(a.action.get("target", ""))
	var obj := world.get_object(target)
	_put("action", "%s %s  [%s]" % [act, (obj.label if obj != null else target), a.state])
	_put("goal", a.goal)
	_put("dest", "—" if a.destination == Vector2.INF else "tile %d, %d" % [floori(a.destination.x / World.TILE), floori(a.destination.y / World.TILE)])
	_put("source", a.decision_source)
	_put("anim", a.anim_name)
	_put("reason", a.reason)
	var tt := ""
	for th in a.thoughts:
		var line := str(th)
		var c := "#ef7a66" if line.begins_with("Ruled out") else ("#f2c66d" if line.begins_with("Doubted") or line.begins_with("Accepted") else ("#7fe0c4" if line.begins_with("Decided") else "#b8cfca"))
		tt += "[color=%s]• %s[/color]\n" % [c, line]
	_thoughts.text = tt.strip_edges() if tt != "" else "—"
	_show_executive(a)
	var stage_missing := Progression.next_missing(a.built_counts, a.tools)
	var spent := a.exhausted_counts()
	var spent_txt := ", ".join(spent.keys().map(func(k): return "%d %s" % [spent[k], k.replace("berry_bush", "bush").replace("tree", "tree")])) if not spent.is_empty() else ""
	_put("stage", "%s%s%s" % [Progression.stage_name(a.stage),
		("  →  next needs " + Blueprints.cost_text(stage_missing).replace("1 axe", "a tool")) if not stage_missing.is_empty() else "",
		("  ·  wild sources spent: " + spent_txt) if spent_txt != "" else ""])
	_put("project", _project_text(a))
	_put("ideas", ", ".join(a.ideas.map(func(i): return "%s (%s)" % [Blueprints.display(str(i.bp)), str(i.get("why", ""))])) if not a.ideas.is_empty() else "none yet")
	_put("tools", ", ".join(a.tools.keys()) if not a.tools.is_empty() else "bare hands")
	var built_parts: Array = []
	for k in a.built_counts:
		built_parts.append("%d %s" % [int(a.built_counts[k]), Blueprints.display(k)])
	_put("built", ", ".join(built_parts) if not built_parts.is_empty() else "nothing yet")
	_put("dream", "%s  (%d dreams)" % [a.dreamer.last_text, a.dreamer.dreams] if a.dreamer.dreams > 0 else "has not dreamed yet")
	var counts := {}
	for id in a.known:
		var kind := str(a.known[id].get("kind", "?"))
		counts[kind] = int(counts.get(kind, 0)) + 1
	var parts: Array = []
	for k in ["berry_bush", "water", "tree", "rock", "shelter", "campfire", "storage", "site"]:
		if counts.has(k):
			var noun: Array = {"berry_bush": ["bush", "bushes"], "water": ["pond", "ponds"], "tree": ["tree", "trees"], "rock": ["rock", "rocks"], "shelter": ["shelter", "shelters"], "campfire": ["campfire", "campfires"], "storage": ["cache", "caches"], "site": ["site", "sites"]}[k]
			parts.append("%d %s" % [counts[k], noun[0] if int(counts[k]) == 1 else noun[1]])
	_put("known", ", ".join(parts) if not parts.is_empty() else "none yet")
	_put("explored", "%.0f%% of land seen" % (a.explored_fraction() * 100.0))
	_put("regions", ", ".join(a.visited_regions.keys().map(func(r): return world.layout.region_name(r))))
	var m := ""
	for i in mini(9, a.journal.recent.size()):
		var e: Dictionary = a.journal.recent[i]
		var kind_colors := {"memory": "#7fe0c4", "dream": "#c9a2f2", "insight": "#f2c66d", "thought": "#8fb8e0"}
		var c: String = kind_colors.get(e.get("kind"), "#d7e6e2" if e.get("success", true) else "#ef7a66")
		m += "[color=#5f7d78]%s[/color]  [color=%s]%s[/color]\n" % [World.format_time(float(e.get("sim_time", 0))), c, str(e.get("text", ""))]
	_memories.text = m.strip_edges()
	var mind := a.mind
	var py := mind.status
	if mind.llm_mode:
		py += " · %s %s" % [str(mind.llm_info.get("provider", "LLM")), str(mind.llm_info.get("model", ""))]
	if mind.thinking:
		py += " · thinking… (world held)"
	elif mind.online and mind.last_latency_ms >= 0:
		py += " · %d ms" % mind.last_latency_ms
	_labels.python.text = py
	_labels.python.add_theme_color_override("font_color", C_ACCENT if mind.online else C_WARN)
	_put("decisions", "%d python (%d by the language model, %d formula fallbacks) · %d local" % [mind.decisions_remote, mind.decisions_llm, mind.llm_fallbacks, mind.decisions_local])
	var counts_p: Dictionary = mind.persisted.get("counts", {})
	if counts_p.is_empty():
		_put("sqlite", "not reachable" if not mind.online else "awaiting first sync")
	else:
		_put("sqlite", "%s episodes · %s places persisted" % [counts_p.get("episodes", "?"), counts_p.get("places", "?")])
	_put("outbox", "%d events queued for Python" % a.journal.outbox.size())
	if world.last_save_msec < 0:
		_put("save", "not yet saved (%s)" % world.load_note)
	else:
		_put("save", "%s %ds ago · %s" % ["ok" if world.last_save_ok else "FAILED", (Time.get_ticks_msec() - world.last_save_msec) / 1000, world.load_note])
	var missing := SpriteLibrary.missing_keys()
	_put("art", "Tiny Swords" if missing.is_empty() else "placeholder for: " + ", ".join(missing))


func _show_executive(a: EchoAgent) -> void:
	var ex := a.executive
	var g: Dictionary = ex.active
	_put("strategy", "%s — %s (%s, priority %.0f)" % [str(g.level).capitalize(), g.label, g.why, float(g.priority)] if not g.is_empty() else "no goal beyond the moment")
	_put("plan", ex.plan_text(ex.plan) + ("  ·  %d formulations weighed" % (ex.plan.get("considered", []) as Array).size() if not ex.plan.is_empty() else ""))
	for res in ["water", "food"]:
		var f: Dictionary = ex.forecast.get(res, {})
		_put("fc_" + res, Forecast.describe(res, f))
		var l: Label = _labels.get("fc_" + res)
		if l != null and not f.is_empty():
			l.add_theme_color_override("font_color", Color(str(STATUS_COLORS.get(str(f.status), "#d7e6e2"))))
	_put("guards", "%d targets set aside · %d strategies banned · %d loops caught · %d recoveries" % [ex.blacklist.size(), ex.bans.size(), int(ex.stats.loops), int(ex.stats.recoveries)])
	var t := ""
	for goal in ex.goals.slice(0, 5):
		var mark := "▶ " if str(goal.key) == str(g.get("key", "")) and str(goal.level) == str(g.get("level", "")) else "   "
		var sub := "    ↳ " if str(goal.get("parent", "")) != "" else ""
		t += "[color=%s]%s%s%s · %s (%.0f)[/color]
" % ["#7fe0c4" if mark != "   " else "#b8cfca", mark, sub, str(goal.level), goal.label, float(goal.priority)]
	for al in ex.alerts.slice(0, 2):
		t += "[color=#f2c66d]⚠ %s  %s[/color]
" % [World.format_time(float(al.t)), str(al.text)]
	_executive.text = t.strip_edges() if t != "" else "—"
	var tr := a.traits
	_put("traits", " · ".join(Traits.KEYS.map(func(k): return "%s %.2f" % [k.replace("_", " ").replace("self preservation", "self-pres."), tr.v(k)])))


func _project_text(a: EchoAgent) -> String:
	if a.project.is_empty():
		return "none"
	var bp_id := str(a.project.bp)
	var name := Blueprints.display(bp_id)
	var needs := a.project_needs()
	var site := world.get_object(str(a.project.get("site", ""))) as ConstructionSite
	var status := ("gathering " + Blueprints.cost_text(needs)) if not needs.is_empty() else "ready to build"
	if site != null:
		status += " · site %d%%" % roundi(site.progress() * 100)
	return "%s — %s" % [name, status]


func _put(id: String, text: String) -> void:
	if _labels.has(id):
		_labels[id].text = text

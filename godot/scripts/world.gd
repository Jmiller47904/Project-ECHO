extends Node2D
const Needs = preload("res://scripts/needs.gd")
const W = 22
const H = 19
const TILE = 32
const SAVE = "user://echo_world.json"
const URL = "http://127.0.0.1:8765/observe"
const DIRS = [Vector2i(1,0),Vector2i(-1,0),Vector2i(0,1),Vector2i(0,-1)]
var needs = Needs.new()
var agent_id = "echo-01"
var cell = Vector2i(10,9)
var pos = Vector2(336,304)
var trees: Array[Vector2i] = [Vector2i(4,4),Vector2i(5,4),Vector2i(9,3),Vector2i(16,5),Vector2i(16,6),Vector2i(6,13),Vector2i(12,14),Vector2i(18,13)]
var resources: Dictionary = {"berry-a":{"kind":"food","x":3,"y":6,"stock":3.0},"berry-b":{"kind":"food","x":14,"y":3,"stock":3.0},"berry-c":{"kind":"food","x":17,"y":15,"stock":3.0},"pond-a":{"kind":"water","x":11,"y":11,"stock":99.0},"pond-b":{"kind":"water","x":3,"y":15,"stock":99.0}}
var known: Dictionary = {}
var visited: Dictionary = {}
var events: Array = []
var feed: Array[String] = []
var path: Array[Vector2i] = []
var action: Dictionary = {}
var offered: Array = []
var request_id = ""
var sent_at = 0
var pending = false
var online = false
var serial = 0
var elapsed = 0.0
var save_clock = 0.0
var decide_clock = 0.0
var rest_clock = 0.0
var reason = "Observing surroundings"
var paused = false
var http: HTTPRequest
var panel: Label
var speed = 1.0

func _ready() -> void:
	load_world()
	pos = center(cell)
	http = HTTPRequest.new()
	http.timeout = 2.0
	add_child(http)
	http.request_completed.connect(on_response)
	var ui = CanvasLayer.new()
	add_child(ui)
	var bg = ColorRect.new()
	bg.position = Vector2(704,0)
	bg.size = Vector2(352,672)
	bg.color = Color("172a2c")
	bg.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(bg)
	panel = Label.new()
	panel.position = Vector2(724,18)
	panel.size = Vector2(312,635)
	panel.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_theme_font_size_override("font_size",16)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	ui.add_child(panel)
	log_line("Simulation initialized")

func center(c: Vector2i) -> Vector2:
	return Vector2(c)*TILE+Vector2(TILE/2.0,TILE/2.0)
func inside(c: Vector2i) -> bool:
	return c.x>=0 and c.x<W and c.y>=0 and c.y<H and not trees.has(c)
func location(r: Dictionary) -> Vector2i:
	return Vector2i(int(r.x),int(r.y))
func key(c: Vector2i) -> String:
	return "%s,%s" % [c.x,c.y]
func new_id() -> String:
	serial += 1
	return "%s-%s-%s" % [agent_id,Time.get_unix_time_from_system(),serial]
func log_line(s: String) -> void:
	feed.push_front(s)
	if feed.size()>5: feed.pop_back()
	print("[ECHO] ",s)

# One breadth-first search yields legal paths and distances around obstacles.
func routes() -> Dictionary:
	var prev: Dictionary = {}
	prev[cell] = cell
	var queue: Array[Vector2i] = [cell]
	var i = 0
	while i<queue.size():
		var a = queue[i]
		i += 1
		for d in DIRS:
			var b: Vector2i = a+d
			if inside(b) and not prev.has(b):
				prev[b] = a
				queue.append(b)
	return prev
func route_to(goal: Vector2i, prev: Dictionary) -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	if not prev.has(goal): return result
	var p = goal
	while p != cell:
		result.push_front(p)
		p = prev[p]
	return result
func sense() -> Array:
	var observations: Array = []
	visited[key(cell)] = true
	for id in resources:
		var r: Dictionary = resources[id]
		if cell.distance_to(location(r))<=5.0:
			var entry = {"id":id,"kind":r.kind,"x":r.x,"y":r.y,"available":r.stock>=1.0}
			known[id] = entry
			observations.append(entry)
	return observations
func candidates() -> Array:
	var prev = routes()
	var list: Array = [{"action":"rest","target":"self","distance":0,"x":cell.x,"y":cell.y}]
	for id in known:
		var r: Dictionary = known[id]
		var goal = location(r)
		if r.available and prev.has(goal):
			list.append({"action":"eat" if r.kind=="food" else "drink","target":id,"distance":route_to(goal,prev).size(),"x":goal.x,"y":goal.y})
	var best = cell
	var best_score = -1.0
	for c in prev:
		var distance = route_to(c,prev).size()
		if distance>=3 and distance<=7:
			var rank = (12.0 if not visited.has(key(c)) else 0.0)+randf()*3.0-distance*0.2
			if rank>best_score:
				best = c
				best_score = rank
	if best!=cell:
		list.append({"action":"explore","target":key(best),"distance":route_to(best,prev).size(),"x":best.x,"y":best.y})
	return list
func ask_brain() -> void:
	var observations = sense()
	offered = candidates()
	request_id = new_id()
	sent_at = Time.get_ticks_msec()
	var payload = {"agent":agent_id,"request_id":request_id,"needs":needs.values,"visible":observations,"position":{"x":cell.x,"y":cell.y},"candidates":offered,"events":events.slice(0,100)}
	pending = true
	var err = http.request(URL,["Content-Type: application/json"],HTTPClient.METHOD_POST,JSON.stringify(payload))
	if err!=OK:
		pending = false
		online = false
		fallback()
func on_response(result: int, status: int, _headers: PackedStringArray, body: PackedByteArray) -> void:
	pending = false
	var data = JSON.parse_string(body.get_string_from_utf8())
	if result!=HTTPRequest.RESULT_SUCCESS or status!=200 or not data is Dictionary:
		online = false
		fallback()
		return
	online = true
	var ack = data.get("ack",[])
	events = events.filter(func(e): return not ack.has(e.id))
	if data.get("request_id","")!=request_id or Time.get_ticks_msec()-sent_at>5000:
		fallback()
		return
	for c in offered:
		if c.action==data.get("action") and c.target==data.get("target"):
			start_action(c,str(data.get("reason","External decision")))
			return
	fallback()
func fallback() -> void:
	var best: Dictionary = offered[0]
	var best_score = -999.0
	for c in offered:
		var score = 0.0
		match c.action:
			"eat": score = needs.values.hunger if needs.values.hunger>=18 else -100.0
			"drink": score = needs.values.thirst if needs.values.thirst>=18 else -100.0
			"rest": score = 100-needs.values.energy
			"explore": score = needs.values.curiosity*0.48+12
		score -= 1.5*c.distance
		if score>best_score:
			best = c
			best_score = score
	start_action(best,"Local survival policy")
func start_action(c: Dictionary, why: String) -> void:
	action = c.duplicate()
	reason = why
	var goal = location(c)
	path = route_to(goal,routes())
	rest_clock = 3.0 if c.action=="rest" else 0.35
	if goal!=cell and path.is_empty():
		finish(false)
		return
	log_line("%s -> %s" % [c.action,c.target])
func finish(success: bool) -> void:
	var a = str(action.action)
	var target = str(action.target)
	if success and (a=="eat" or a=="drink"):
		success = resources.has(target) and location(resources[target])==cell and resources[target].stock>=1.0
		if success and a=="eat": resources[target].stock -= 1.0
	if success: needs.satisfy(a)
	events.append({"id":new_id(),"action":a,"target":target,"success":success,"sim_time":elapsed,"needs":needs.values.duplicate()})
	log_line(("Completed " if success else "Failed ")+a)
	action.clear()
	path.clear()
	decide_clock = 0.5
	sense()
	save_world()
func _process(delta: float) -> void:
	if not paused:
		var dt = minf(delta,0.1)*speed
		elapsed += dt
		needs.tick(dt,not path.is_empty())
		for id in resources:
			if resources[id].kind=="food": resources[id].stock = minf(3.0,resources[id].stock+dt/30.0)
		if not path.is_empty():
			pos = pos.move_toward(center(path[0]),dt*92.0)
			if pos.distance_to(center(path[0]))<0.01:
				cell = path.pop_front()
				sense()
		elif not action.is_empty():
			rest_clock -= dt
			if rest_clock<=0: finish(true)
		elif not pending:
			decide_clock -= dt
			if decide_clock<=0: ask_brain()
		save_clock += delta
		if save_clock>5:
			save_clock=0
			save_world()
	update_panel()
	queue_redraw()
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_SPACE: paused = not paused
			KEY_1: speed = 1.0
			KEY_2: speed = 2.0
			KEY_3: speed = 4.0
			KEY_S: save_world(); log_line("World saved")
	if event is InputEventMouseButton and event.pressed and event.button_index==MOUSE_BUTTON_LEFT:
		var c = Vector2i((event.position/float(TILE)).floor())
		if inside(c) and not resources.values().any(func(r): return location(r)==c):
			var id = "berry-"+key(c)
			resources[id] = {"kind":"food","x":c.x,"y":c.y,"stock":3.0}
			log_line("Observer planted berries")
			sense()
			save_world()
func update_panel() -> void:
	panel.text = "P R O J E C T   E C H O\nArtificial life observatory\n\nAgent: "+agent_id+"\nCognition: "+("Python online" if online else "Local / connecting")+"\nSim time: %.1fs   |   %sx\n" % [elapsed,speed]
	for k in needs.values:
		var v = float(needs.values[k])
		var filled = int(v/10)
		panel.text += "%s  %3.0f  %s%s\n" % [k.capitalize(),v,"■".repeat(filled),"□".repeat(10-filled)]
	panel.text += "\nACTION: "+str(action.get("action","thinking"))+"\n"+reason+"\n\nKnown places: %s | Visited: %s\nQueued memories: %s\n\nRECENT EVENTS\n" % [known.size(),visited.size(),events.size()]+"\n".join(feed)+"\n\nClick: plant berries\nSpace: pause | 1/2/3: speed\nS: save"+("\nPAUSED" if paused else "")
func _draw() -> void:
	for y in H:
		for x in W:
			var c = Vector2i(x,y)
			var tint = Color("83aa65") if (x+y)%2==0 else Color("87ae69")
			draw_rect(Rect2(Vector2(c)*TILE,Vector2(TILE,TILE)),tint)
			if (x*7+y*13)%5==0: draw_line(center(c)+Vector2(-6,7),center(c)+Vector2(-4,3),Color("6f9258"),1)
	for c in trees:
		var p = center(c)
		draw_rect(Rect2(p+Vector2(-3,0),Vector2(6,13)),Color("70503d"))
		draw_colored_polygon(PackedVector2Array([p+Vector2(-15,7),p+Vector2(0,-21),p+Vector2(15,7)]),Color("245b46"))
		draw_colored_polygon(PackedVector2Array([p+Vector2(-11,-1),p+Vector2(0,-24),p+Vector2(11,-1)]),Color("39795a"))
	for id in resources:
		var r = resources[id]
		var p = center(location(r))
		if r.kind=="water":
			draw_circle(p,15,Color("377d98")); draw_circle(p+Vector2(-3,-3),10,Color("63b6c2"))
		else:
			draw_circle(p,12,Color("346f43")); draw_circle(p+Vector2(-4,-3),8,Color("4b9250"))
			for i in mini(3,int(r.stock)):
				draw_circle(p+Vector2(-6+i*6,-2+(i%2)*6),3,Color("e67a79"))
	var last = pos
	for c in path:
		draw_line(last,center(c),Color(1,1,1,0.35),2); last=center(c)
	var bob = sin(elapsed*13.0)*2.0 if not path.is_empty() else 0.0
	var p = pos+Vector2(0,bob)
	draw_circle(pos+Vector2(0,9),11,Color(0.1,0.2,0.1,0.3))
	draw_rect(Rect2(p+Vector2(-7,1),Vector2(14,12)),Color("486a9f"))
	draw_circle(p+Vector2(0,-5),9,Color("e9c4a0"))
	draw_arc(p+Vector2(0,-7),9,PI,TAU,16,Color("744c39"),5)
	draw_circle(p+Vector2(3,-4),1.5,Color("27343b"))
	draw_arc(pos,5*TILE,0,TAU,80,Color(1,1,1,0.13),1)
	draw_string(ThemeDB.fallback_font,Vector2(12,640),"ECHO / Autonomous woodland habitat",HORIZONTAL_ALIGNMENT_LEFT,-1,18,Color("dce6cd"))
func save_world() -> void:
	var data = {"agent":agent_id,"cell":[cell.x,cell.y],"needs":needs.values,"resources":resources,"known":known,"visited":visited,"events":events,"serial":serial,"elapsed":elapsed}
	var f = FileAccess.open(SAVE+".tmp",FileAccess.WRITE)
	if f==null: return
	f.store_string(JSON.stringify(data)); f.close()
	DirAccess.rename_absolute(ProjectSettings.globalize_path(SAVE+".tmp"),ProjectSettings.globalize_path(SAVE))
func load_world() -> void:
	if not FileAccess.file_exists(SAVE): return
	var d = JSON.parse_string(FileAccess.get_file_as_string(SAVE))
	if not d is Dictionary: return
	agent_id = str(d.get("agent",agent_id))
	var xy = d.get("cell",[10,9])
	cell = Vector2i(int(xy[0]),int(xy[1]))
	needs.values = d.get("needs",needs.values)
	resources = d.get("resources",resources)
	known = d.get("known",{})
	visited = d.get("visited",{})
	events = d.get("events",[])
	serial = int(d.get("serial",0))
	elapsed = float(d.get("elapsed",0))
func _notification(what: int) -> void:
	if what==NOTIFICATION_WM_CLOSE_REQUEST: save_world()

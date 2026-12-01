class_name FallbackArt
extends RefCounted
## Procedural placeholder art used only when a Tiny Swords file is missing.
## Kept deliberately simple; it exists so the simulation is never blocked on art.


static func _img(w: int, h: int) -> Image:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	return img


static func _disc(img: Image, c: Vector2, r: float, col: Color) -> void:
	for y in range(maxi(0, int(c.y - r)), mini(img.get_height(), int(c.y + r) + 1)):
		for x in range(maxi(0, int(c.x - r)), mini(img.get_width(), int(c.x + r) + 1)):
			if Vector2(x + 0.5, y + 0.5).distance_to(c) <= r:
				img.set_pixel(x, y, col)


static func anchor(key: String, size: Vector2) -> Vector2:
	match key:
		"shelter", "house": return Vector2(size.x / 2.0, size.y - 4)
		"campfire_ring": return Vector2(size.x / 2.0, size.y - 6)
		_: return Vector2(size.x / 2.0, size.y - 4)


static func sprite(key: String) -> Image:
	match key:
		"tree":
			var img := _img(96, 128)
			img.fill_rect(Rect2i(42, 84, 12, 40), Color("70503d"))
			_disc(img, Vector2(48, 50), 34, Color("245b46"))
			_disc(img, Vector2(40, 40), 24, Color("39795a"))
			_disc(img, Vector2(58, 58), 18, Color("2f6b4f"))
			return img
		"tree_stump":
			var img := _img(64, 64)
			img.fill_rect(Rect2i(24, 36, 16, 24), Color("70503d"))
			img.fill_rect(Rect2i(24, 34, 16, 4), Color("c8a070"))
			return img
		"bush":
			var img := _img(64, 64)
			_disc(img, Vector2(32, 38), 22, Color("346f43"))
			_disc(img, Vector2(26, 32), 14, Color("4b9250"))
			return img
		"rock":
			var img := _img(64, 64)
			_disc(img, Vector2(32, 42), 18, Color("7b8088"))
			_disc(img, Vector2(28, 38), 11, Color("a1a7ad"))
			return img
		"shelter":
			var img := _img(128, 160)
			img.fill_rect(Rect2i(16, 70, 96, 86), Color("b9875a"))
			for i in 56:
				img.fill_rect(Rect2i(8 + i, 70 - i, 112 - 2 * i, 1), Color("a8433f"))
			img.fill_rect(Rect2i(52, 110, 24, 46), Color("4a2f23"))
			return img
		"flower_red", "flower_yellow", "flower_white", "flower_blue":
			var col := {"flower_red": Color("e2574c"), "flower_yellow": Color("f2cf4a"), "flower_white": Color("f4f1e6"), "flower_blue": Color("6f8fe0")}[key] as Color
			var img := _img(16, 16)
			img.fill_rect(Rect2i(7, 8, 2, 7), Color("3f7a3a"))
			_disc(img, Vector2(8, 6), 3.5, col)
			_disc(img, Vector2(8, 6), 1.2, Color("f6e27a"))
			return img
		"grass_tuft":
			var img := _img(16, 16)
			for i in 4:
				img.fill_rect(Rect2i(3 + i * 3, 6 + (i % 2) * 3, 2, 9 - (i % 2) * 3), Color("5f8f45"))
			return img
		"berry":
			var img := _img(8, 8)
			_disc(img, Vector2(4, 4), 3, Color("d9364a"))
			img.set_pixel(3, 2, Color("ff9aa6"))
			return img
		"campfire_ring":
			# Ring of stones under the campfire flame (the pack has no fire pit).
			var img := _img(48, 24)
			_disc(img, Vector2(24, 13), 10, Color("3b2a22"))
			for i in 8:
				var a := TAU * i / 8.0
				_disc(img, Vector2(24, 13) + Vector2(cos(a) * 16, sin(a) * 7), 4.2, Color("8a8f96"))
				_disc(img, Vector2(23, 12) + Vector2(cos(a) * 16, sin(a) * 7), 2.2, Color("b4b9bf"))
			img.fill_rect(Rect2i(16, 11, 16, 3), Color("6b4a33"))
			return img
		"campfire":
			var img := _img(48, 48)
			_disc(img, Vector2(24, 34), 9, Color("e8742f"))
			_disc(img, Vector2(24, 30), 6, Color("f7c04a"))
			return img
		"barrel":
			var img := _img(48, 56)
			img.fill_rect(Rect2i(10, 14, 28, 38), Color("7a4f32"))
			for y in [18, 32, 46]:
				img.fill_rect(Rect2i(9, y, 30, 3), Color("4c3a2c"))
			img.fill_rect(Rect2i(12, 12, 24, 4), Color("5aa7d6"))
			return img
		"storage":
			var img := _img(64, 64)
			for i in 3:
				img.fill_rect(Rect2i(10 + i * 4, 40 - i * 9, 44 - i * 8, 8), Color("8a5a3b"))
				img.fill_rect(Rect2i(10 + i * 4, 40 - i * 9, 6, 8), Color("c89b6a"))
			return img
		"house":
			var img := _img(128, 176)
			img.fill_rect(Rect2i(14, 80, 100, 90), Color("c9a77c"))
			for i in 60:
				img.fill_rect(Rect2i(6 + i, 80 - i, 116 - 2 * i, 1), Color("3d6fa8"))
			img.fill_rect(Rect2i(52, 122, 24, 48), Color("4a2f23"))
			return img
		"bridge_h", "bridge_v":
			# Wooden planks spanning one 64 px water tile.
			var img := _img(64, 64)
			for i in 8:
				var col := Color("9b6b43") if i % 2 == 0 else Color("8a5d3a")
				if key == "bridge_h":
					img.fill_rect(Rect2i(i * 8, 10, 7, 44), col)
				else:
					img.fill_rect(Rect2i(10, i * 8, 44, 7), col)
			if key == "bridge_h":
				img.fill_rect(Rect2i(0, 8, 64, 3), Color("5a3b26"))
				img.fill_rect(Rect2i(0, 53, 64, 3), Color("5a3b26"))
			else:
				img.fill_rect(Rect2i(8, 0, 3, 64), Color("5a3b26"))
				img.fill_rect(Rect2i(53, 0, 3, 64), Color("5a3b26"))
			return img
		_:
			var img := _img(32, 32)
			img.fill(Color(1, 0, 1, 0.6))
			return img


## 4x4 "block4" atlas: columns left/center/right/single, rows top/mid/bottom/single.
## Open edges are faded so terrain transitions remain visible without the pack.
static func tiles(key: String) -> Image:
	if key == "water":
		var w := _img(64, 64)
		w.fill(Color("4a9fb0"))
		return w
	var base := Color("83aa65") if key == "ground" else Color("b9915f")
	var edge := Color("5d7d47") if key == "ground" else Color("94714a")
	var img := _img(256, 256)
	for ty in 4:
		for tx in 4:
			var open_l := tx == 0 or tx == 3
			var open_r := tx == 2 or tx == 3
			var open_t := ty == 0 or ty == 3
			var open_b := ty == 2 or ty == 3
			for y in 64:
				for x in 64:
					var px := tx * 64 + x
					var py := ty * 64 + y
					var inset := 6 if key == "ground" else 10
					var outside := (open_l and x < inset) or (open_r and x >= 64 - inset) or (open_t and y < inset) or (open_b and y >= 64 - inset)
					if outside:
						continue
					var near := (open_l and x < inset + 3) or (open_r and x >= 61 - inset) or (open_t and y < inset + 3) or (open_b and y >= 61 - inset)
					var col := edge if near else base
					if (px * 7 + py * 13) % 23 == 0:
						col = col.darkened(0.08)
					img.set_pixel(px, py, col)
	return img


## Placeholder animated character: a bobbing figure, one animation per action.
static func animation(key: String) -> Dictionary:
	var sf := SpriteFrames.new()
	sf.remove_animation("default")
	var names := ["idle", "walk", "gather_wood", "gather_stone", "gather_food", "eat", "drink", "rest", "interact"]
	for n in names:
		sf.add_animation(n)
		sf.set_animation_speed(n, 6.0 if n != "rest" else 2.0)
		for f in 2:
			var img := _img(64, 64)
			var bob := f * 2 if n != "idle" else f
			_disc(img, Vector2(32, 58), 10, Color(0.1, 0.2, 0.1, 0.3))
			img.fill_rect(Rect2i(25, 34 + bob, 14, 16), Color("486a9f"))
			_disc(img, Vector2(32, 26 + bob), 9, Color("e9c4a0"))
			img.fill_rect(Rect2i(23, 17 + bob, 18, 5), Color("744c39"))
			if n.begins_with("gather") or n == "interact":
				img.fill_rect(Rect2i(40, 30 + f * 6, 10, 3), Color("c0c0c0"))
			if n == "rest":
				img.fill_rect(Rect2i(44, 10 - f * 3, 6, 2), Color.WHITE)
			sf.add_frame(n, ImageTexture.create_from_image(img))
	return {"frames": sf, "frame_size": Vector2(64, 64), "anchor": Vector2(32, 58)}

class_name SpriteLibrary
extends RefCounted
## Central lookup for every texture, animation and tile atlas used by the world.
##
## Art is described by res://assets/tiny_swords/manifest.json, which maps
## logical keys ("tree", "pawn", "ground") to real files, frame sizes and
## anchors measured from the Tiny Swords pack. Any key whose file is missing
## falls back to a procedurally generated placeholder, so the simulation still
## runs (and headless tests still pass) on a machine without the asset pack.
##
## Everything is cached in static variables; no autoload is required.

const MANIFEST_PATH := "res://assets/tiny_swords/manifest.json"

static var _manifest: Dictionary = {}
static var _loaded := false
static var _textures: Dictionary = {}
static var _frames: Dictionary = {}
static var _missing: Array[String] = []


static func manifest() -> Dictionary:
	if not _loaded:
		_loaded = true
		if FileAccess.file_exists(MANIFEST_PATH):
			var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(MANIFEST_PATH))
			if parsed is Dictionary:
				_manifest = parsed
	return _manifest


## Keys that were requested but had to use procedural placeholders.
static func missing_keys() -> Array[String]:
	return _missing


static func using_pack() -> bool:
	return not manifest().is_empty() and _missing.is_empty()


## Loads an image file as a texture. Uses the imported resource when the
## editor has imported it, otherwise decodes the PNG directly so that
## headless runs work before the first editor import.
static func load_file(path: String) -> Texture2D:
	if path == "":
		return null
	if _textures.has(path):
		return _textures[path]
	var tex: Texture2D = null
	if ResourceLoader.exists(path):
		tex = load(path) as Texture2D
	if tex == null and FileAccess.file_exists(path):
		var img := Image.load_from_file(ProjectSettings.globalize_path(path))
		if img != null and not img.is_empty():
			tex = ImageTexture.create_from_image(img)
	if tex != null:
		_textures[path] = tex
	return tex


## Returns {texture, anchor: Vector2, region: Rect2 (may be empty)} for a static sprite.
static func sprite(key: String) -> Dictionary:
	var entry: Dictionary = manifest().get("textures", {}).get(key, {})
	var tex := load_file(str(entry.get("file", "")))
	if tex != null:
		var region := Rect2()
		if entry.has("region"):
			var r: Array = entry.region
			region = Rect2(r[0], r[1], r[2], r[3])
		var size: Vector2 = region.size if region.has_area() else tex.get_size()
		var anchor := Vector2(size.x / 2.0, size.y)
		if entry.has("anchor"):
			anchor = Vector2(entry.anchor[0], entry.anchor[1])
		return {"texture": tex, "anchor": anchor, "region": region}
	_note_missing(key)
	var cache_key := "fallback:" + key
	if not _textures.has(cache_key):
		_textures[cache_key] = ImageTexture.create_from_image(FallbackArt.sprite(key))
	var t: Texture2D = _textures[cache_key]
	return {"texture": t, "anchor": FallbackArt.anchor(key, t.get_size()), "region": Rect2()}


## Builds (and caches) SpriteFrames for an animated entity such as "pawn".
## Returns {frames: SpriteFrames, anchor: Vector2, frame_size: Vector2}.
static func animation_set(key: String) -> Dictionary:
	if _frames.has(key):
		return _frames[key]
	var entry: Dictionary = manifest().get("animations", {}).get(key, {})
	var sf := SpriteFrames.new()
	sf.remove_animation("default")
	var frame_size := Vector2(64, 64)
	var anchor := Vector2(32, 56)
	var any_real := false
	if not entry.is_empty():
		frame_size = Vector2(entry.frame_size[0], entry.frame_size[1])
		anchor = Vector2(entry.anchor[0], entry.anchor[1]) if entry.has("anchor") else Vector2(frame_size.x / 2.0, frame_size.y)
		var anims: Dictionary = entry.get("anims", {})
		for anim_name in anims:
			var a: Dictionary = anims[anim_name]
			var tex := load_file(str(a.get("file", "")))
			if tex == null:
				continue
			any_real = true
			sf.add_animation(anim_name)
			sf.set_animation_speed(anim_name, float(a.get("fps", 8)))
			sf.set_animation_loop(anim_name, bool(a.get("loop", true)))
			var count := int(a.get("frames", int(tex.get_width() / frame_size.x)))
			var row := int(a.get("row", 0))
			var start := int(a.get("start", 0))
			for i in count:
				var at := AtlasTexture.new()
				at.atlas = tex
				at.region = Rect2(Vector2((start + i) * frame_size.x, row * frame_size.y), frame_size)
				sf.add_frame(anim_name, at)
	if not any_real:
		_note_missing(key)
		var fb := FallbackArt.animation(key)
		sf = fb.frames
		frame_size = fb.frame_size
		anchor = fb.anchor
	var result := {"frames": sf, "anchor": anchor, "frame_size": frame_size}
	_frames[key] = result
	return result


## Tile atlas description for terrain layers ("ground", "water", "path").
## Returns {texture, tile: int, origin: Vector2i, layout: String}.
static func tile_atlas(key: String) -> Dictionary:
	var entry: Dictionary = manifest().get("tiles", {}).get(key, {})
	var tex := load_file(str(entry.get("file", "")))
	if tex != null:
		var o: Array = entry.get("origin", [0, 0])
		return {"texture": tex, "tile": int(entry.get("tile", 64)), "origin": Vector2i(o[0], o[1]), "layout": str(entry.get("layout", "block4"))}
	_note_missing(key)
	var cache_key := "fallback_tiles:" + key
	if not _textures.has(cache_key):
		_textures[cache_key] = ImageTexture.create_from_image(FallbackArt.tiles(key))
	return {"texture": _textures[cache_key], "tile": 64, "origin": Vector2i.ZERO, "layout": "block4" if key != "water" else "single"}


static func _note_missing(key: String) -> void:
	if not _missing.has(key):
		_missing.append(key)

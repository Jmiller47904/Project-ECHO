# Tiny Swords assets

**Status: imported** (2026-11-27) from `Tiny Swords (Free Pack).zip`.
`manifest.json` is written from measured values (frame sizes from
`inventory.md`, anchors from per-frame opaque bounds). The pack has no berry,
flower or grass-tuft sprites, so `berry`, `flower_*` and `grass_tuft` still
use procedural placeholders (`scripts/managers/fallback_art.gd`); the
observatory's *Art* row lists them.

### What is in use

| Key | File (source in pack) | Notes |
|---|---|---|
| `pawn` | `characters/pawn_*.png` (Units/Blue Units/Pawn) | 192x192 frames, anchor [96, 130] |
| `tree` | `resources/tree1.png` (Wood/Trees/Tree1) | 8 frames of **192x256** (not square), anchor [96, 234] |
| `tree_stump` | `resources/stump1.png` (Wood/Trees/Stump 1) | same anchor as the tree, so it sits in place |
| `bush` | `decorations/bush1.png` (Decorations/Bushes/Bushe1) | 8 frames 128x128, anchor [64, 76] |
| `rock` | `decorations/rock2.png` (Decorations/Rocks/Rock2) | anchor [32, 50] |
| `shelter` | `buildings/house1_blue.png` (Blue Buildings/House1) | anchor [64, 168] |
| `ground` | `terrain/tilemap_color1.png` | flat-ground 4x4 block at origin [0, 0] matches `block4` |
| `path` | `terrain/tilemap_color4.png` | the pack has no dirt tile; the olive grass variant stands in |
| `water` | `terrain/water.png` (Water Background color) | single tile |
| `foam` | `terrain/water_foam.png` | 16 frames 192x192 |
| `campfire` | `effects/fire_01.png` (Particle FX/Fire_01) | burst strip; frames 2–5 (the steady flame) loop, anchor [32, 60] |
| `storage` | `resources/wood_pile.png` (Wood Resource) | anchor [32, 46] |
| `house` | `buildings/house2_blue.png` (Blue Buildings/House2) | the house ECHO builds, anchor [64, 174] |

`campfire_ring`, `bridge_h` and `bridge_v` have no pack equivalent and use
procedural art.

Pawn clip mapping: `idle`→Pawn_Idle, `walk`→Pawn_Run,
`gather_wood`→Interact Axe, `gather_stone`→Interact Pickaxe,
`gather_food`→Interact Knife, `interact`→Interact Hammer,
`idle_wood`/`walk_wood`→Idle/Run Wood. `eat`, `drink` and `rest` are left on
their fallbacks (`eat→gather_food`, `drink→interact`, `rest→idle`).

`_pack/` contains a `.gdignore` so Godot does not import the raw pack.

## Import steps

1. Download **Tiny Swords (Free Pack).zip** from
   https://pixelfrog-assets.itch.io/tiny-swords (pay-what-you-want; $0 works).
2. From the project root, run the inventory tool:
   ```
   py -3 -I tools/inspect_assets.py "C:/Users/<you>/Downloads/Tiny Swords (Free Pack).zip"
   ```
   It extracts the archive into `godot/assets/tiny_swords/_pack/` (git-ignored)
   and writes `inventory.md` listing every PNG with its real pixel size and
   likely frame count.
3. Copy the files in use into the category folders below. Then write
   `manifest.json` from the inventory: measured sizes, frame counts and
   anchors, not assumed ones.
4. Open the project in the Godot editor once so the PNGs are imported.
   Canvas filtering is already set to nearest-neighbour in `project.godot`.

| Folder | Contents |
|---|---|
| `terrain/` | ground tileset, water, foam |
| `characters/` | pawn/worker animation strips |
| `resources/` | trees, stumps |
| `buildings/` | house used as the shelter |
| `decorations/` | bushes, rocks, flowers, tufts |
| `effects/` | dust and other effects |
| `ui/` | reserved for observatory skinning |

## manifest.json format

```json
{
  "textures": {
    "rock":  {"file": "res://assets/tiny_swords/decorations/<file>.png", "anchor": [32, 56]},
    "shelter": {"file": "res://assets/tiny_swords/buildings/<file>.png", "region": [0, 0, 128, 192], "anchor": [64, 184]}
  },
  "animations": {
    "pawn": {
      "frame_size": [192, 192], "anchor": [96, 136],
      "anims": {
        "idle": {"file": "res://.../<idle strip>.png", "frames": 8, "fps": 8},
        "walk": {"file": "res://.../<run strip>.png", "frames": 6, "fps": 10}
      }
    },
    "tree": {"frame_size": [192, 256], "anchor": [96, 230], "anims": {"sway": {"file": "...", "frames": 8, "fps": 6}}},
    "foam": {"frame_size": [192, 192], "anims": {"loop": {"file": "...", "frames": 8, "fps": 8}}}
  },
  "tiles": {
    "ground": {"file": "res://.../<tilemap>.png", "tile": 64, "origin": [0, 0], "layout": "block4"},
    "path":   {"file": "res://.../<tilemap>.png", "tile": 64, "origin": [0, 0], "layout": "block4"},
    "water":  {"file": "res://.../<water>.png",   "tile": 64, "origin": [0, 0], "layout": "single"}
  }
}
```

The numbers above illustrate the schema only. Replace them with the measured
values from `inventory.md`.

* `anchor` is the pixel inside a frame that sits on the object's feet, which
  is what Y-sorting uses. The default is the bottom centre.
* `block4` is a 4×4 block of 64 px tiles: columns left / centre / right /
  single-width, rows top / middle / bottom / single-height. The autotiler in
  `terrain_builder.gd` picks pieces from 4-neighbour occupancy.
* Any key may also appear under `animations` instead of `textures` (for
  example a swaying tree); interactables use an AnimatedSprite2D automatically
  and offset each instance's start frame.

### Keys the code requests

`textures`: `tree_stump`, `bush`, `rock`, `shelter`, `berry`, `flower_red`,
`flower_yellow`, `flower_white`, `flower_blue`, `grass_tuft`.
`animations`: `pawn` (required), `tree`, `foam` (optional).
`tiles`: `ground`, `path`, `water`.

### Pawn animation names and fallbacks

The agent requests these names. When a clip is missing, the first available
fallback plays. The observatory shows this as `want→played`, for example
`walk_wood→walk`.

| Requested | Used for | Fallback chain |
|---|---|---|
| `idle` | standing, deliberating | — |
| `walk` | moving | `idle` |
| `gather_wood` | gathering at trees | `interact`, `idle` |
| `gather_stone` | gathering at rocks | `interact`, `idle` |
| `gather_food` | picking berries (first half of eating at a bush) | `interact`, `idle` |
| `eat` | eating | `gather_food`, `interact`, `idle` |
| `drink` | drinking at a shore | `interact`, `idle` |
| `rest` | resting outdoors (hidden inside the shelter) | `idle` at 45% speed plus a "z z" marker |
| `interact` | inspecting objects | `idle` |
| `walk_wood`, `idle_wood` | carrying wood | `walk`, `idle` |

Pixel art packs rarely include eating, drinking or resting clips. Expect to map
`gather_food` to a knife or interact strip, `drink` to an interact strip, and
leave `rest` on the fallback. Record the actual mapping here once it's chosen.

## Licence and attribution

Tiny Swords is by **Pixel Frog** (https://pixelfrog-assets.itch.io). The itch.io
page states the pack may be used in personal and commercial projects and
modified as needed. The older "TS_old version" upload is CC0. The free-pack zip
ships no licence file, so the itch.io page is the only stated terms; don't
redistribute the raw pack. Until then the extracted `_pack/` folder stays out of git, and
only the files actually used should be committed. Credit "Tiny Swords by Pixel
Frog" in any public build.

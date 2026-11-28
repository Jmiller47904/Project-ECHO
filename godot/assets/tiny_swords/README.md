# Tiny Swords assets

**Status: not yet imported.** The pack was not present on the development
machine, and automated download from itch.io was not permitted, so the
simulation currently runs on procedural placeholder art
(`scripts/managers/fallback_art.gd`). Nothing else depends on the art: once
the files and manifest are in place, `SpriteLibrary` picks them up and the
placeholders disappear. The observatory's *Art* row shows which keys are still
using placeholders.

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
modified as needed. The older "TS_old version" upload is CC0. Read the licence
file shipped inside the zip (`inspect_assets.py` lists it) before redistributing
the raw files. Until then the extracted `_pack/` folder stays out of git, and
only the files actually used should be committed. Credit "Tiny Swords by Pixel
Frog" in any public build.

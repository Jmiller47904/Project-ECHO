# ECHO v0.2 architecture

## What changed from v0.1

v0.1 was a single `world.gd` (about 300 lines) that drew everything with
`_draw()` on a 22×19 grid with breadth-first-search movement. v0.2 splits that
into scene-based modules while keeping the same contract with Python and the
same need rates. The v0.1 code is preserved at git tag `v0.1.0`.

```
godot/
  scenes/world/world.tscn            World (root) + Terrain, Entities (Y-sorted), DebugOverlay, camera, tools, Observatory
  scenes/characters/echo_agent.tscn  EchoAgent (CharacterBody2D)
  scenes/resources/*.tscn            tree, berry_bush, rock, water_source
  scenes/buildings/shelter.tscn
  scenes/ui/observatory.tscn
  scripts/managers/    world.gd (registry, time, placement, persistence entry points)
                       save_manager.gd, sprite_library.gd (manifest + cache), fallback_art.gd
  scripts/environment/ world_layout.gd (pure-data generation), terrain_builder.gd (TileMapLayers, autotiling, coast collision)
                       interactable.gd + tree/berry_bush/water_source/rock/shelter
  scripts/navigation/  nav_grid.gd (AStarGrid2D, ref-counted obstacles, smoothing)
  scripts/character/   echo_agent.gd, needs.gd
  scripts/cognition/   cognition_client.gd (HTTP + validation), local_policy.gd, memory_journal.gd
  scripts/ui/          observatory.gd, debug_overlay.gd, observer_camera.gd, observer_tools.gd
  tests/               test_runner.tscn/.gd (headless scenario suite)
server/cognition.py    Python policy + SQLite
tools/                 inspect_assets.py, run_all_tests.ps1
```

## Authority and data flow

```
 perception (radius) ──► EchoAgent.known (beliefs) ──► build_candidates()  [reachability-checked]
                                                              │
                         CognitionClient ── POST /observe ──► Python chooses one offered candidate
                              │   validates request_id, age ≤ 5 s, (action,target) ∈ offered
                              └── else / offline ──► LocalPolicy (same formula, local experience)
 start_action() re-validates: target exists, path exists ─► move_and_slide along path
 arrival: Interactable.can_perform() on *real* state ─► perform() ─► needs / inventory
 every outcome & memory ─► MemoryJournal.outbox ─► events in next /observe ─► ack removes them
```

Godot owns all physical state. Python never receives an action it can invent:
it may only choose among candidates. Every choice is checked again against
the real world when the agent arrives, which is how stale beliefs turn into
experiences such as "found the berry bush depleted".

## Key decisions

* **AStarGrid2D rather than NavigationRegion2D/NavigationAgent2D.** The
  observer edits the world at runtime, the tests need deterministic answers,
  and the whole thing must run headless. A grid gives exact reachability
  checks and O(1) obstacle updates. Physical safety comes from the
  CharacterBody2D colliding with every obstacle: collision shapes sit strictly
  inside the blocked navigation cells. Switching to the navigation server
  later only means replacing `NavGrid`.
* **Data-driven art.** All art goes through `SpriteLibrary` and
  `manifest.json`, with procedural fallbacks, so the simulation and tests never
  depend on the pack being present.
* **Deterministic world, delta saves.** The layout regenerates from its seed.
  Saves store object state by stable ID plus observer-placed objects, so they
  stay small and survive layout additions.
* **Same scoring on both sides.** `local_policy.gd` mirrors
  `server/cognition.py`, so behaviour stays continuous across disconnects. Any
  change to one must be made in the other; the unit tests and the scenario
  suite both cover the policy.

## Extension points

| Future feature | Where it plugs in |
|---|---|
| Multiple agents | `World.agents` already holds a list; each agent has its own id, journal, mind and memory. Remaining work: spawning, per-agent save entries (already a list), and agents perceiving each other. |
| Day/night, weather, seasons | A `World` clock signal; `Needs.tick` and `Interactable.simulate` already receive scaled time; regrowth rates are per object. |
| Agriculture, hunting, fishing | New `Interactable` subclasses with new `actions`; the candidate builder and policies need one `urgency` entry each. |
| Inventory, crafting, construction | `EchoAgent.inventory`, `Shelter.storage` and `take_storable()`; `World.place_object` is the construction primitive. |
| Social interaction, relationships, emotion, personality | Add state to `EchoAgent` (like `Needs`) and include it in the `/observe` payload; the journal already records events with free-form notes. |
| Language model, long-term goals, reflection | Python side: the `goal` field and episode notes give a model context. It must still answer with one offered candidate. |
| Procedural expansion | Append to `WorldLayout.REGIONS` or call `add_pond`/`_populate_region`; IDs are namespaced per region and RNGs are seeded per region. |

## Behaviour changes found through testing

The first long survival runs failed, and the fixes changed behaviour:

1. With no water in perception range at spawn, the agent wandered until thirst
   reached 100. **Fix:** a "search" action whose urgency comes from the unmet
   need, and a small spring in the clearing just outside initial perception.
2. A linear thirst urgency let a distant pond lose to nearby curiosity until
   too late. **Fix:** escalating drives above 55, in both policies.
3. Only the 24 nearest known objects were considered, so among rocks the
   ponds dropped out. **Fix:** a cap of 5 per kind instead of a global cap.
4. Long rests committed the agent while thirst climbed. **Fix:** a critical-need
   interrupt at 88, logged as `interrupted` and excluded from preference
   learning.
5. Gathering dominated idle time (30 times in 5 minutes). **Fix:** lower gather
   urgency (`curiosity × 0.15 + 4`).

## Outstanding issues

* **Tiny Swords art is not integrated.** Import it with `tools/inspect_assets.py`,
  then write `manifest.json` from the measured inventory, map the pawn
  animations and record the fallbacks. This is the remaining blocker for v0.2.0.
* Placeholder paths render as hard-edged blocks. The `block4` autotiler has
  no inner-corner pieces, so diagonal notches show seams. Real tiles will look
  better, but inner corners need extra atlas pieces or a TileSet terrain set.
* Rest is the most frequent action (about 250 per hour offline) because
  resting outdoors is the default when nothing is pressing. Behaviour is
  correct, but an "idle/observe" action would read more naturally.
* With Python online, minimum energy runs lower (about 35–58) than offline
  (about 80), because the shared test database accumulates experience across
  runs and biases target choice. This is worth measuring rather than tuning
  away.
* The offline outbox grows to its cap of 900 in about an hour without Python.
  When full, the oldest perceptual memory is dropped first. Long offline
  periods therefore lose memories, though never outcomes before memories.
* The observer cannot remove objects, so the "remembered place no longer
  exists" path is implemented but only reachable through code.
* The service has no authentication or TLS and no database retention policy,
  as in v0.1.
* `Engine.time_scale` drives simulation speed, which also scales HTTP timeouts
  (2 s at 1× is 0.25 s at 8×). Localhost replies take milliseconds, so this
  hasn't caused failures, but a remote brain would need unscaled timers.

## Recommended next milestone (v0.3)

1. Finish the asset integration, then do a visual pass on scale, anchors and
   foam.
2. Add consequences: health, starvation and dehydration effects, and sleep
   tied to a day/night clock.
3. Memory retrieval: let Python return a short "reflection" per decision built
   from episode notes, and show it in the observatory. Add retention and decay
   to the database.
4. Add a second agent to test multi-agent perception and shared resources.
5. Export behaviour metrics (needs over time, actions per hour, exploration
   rate) to compare policies, including an optional language-model policy
   restricted to the offered candidates.

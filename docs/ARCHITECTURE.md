# ECHO v0.2 architecture

> **v0.3 (adaptive cognition)** adds an executive layer, a GOAP planner,
> resource forecasting, personality traits, finite rain-fed water, and
> deadlock prevention on top of everything below. The root-cause analysis
> of the hunger/thirst livelock and the full design are in
> [`COGNITION.md`](COGNITION.md). The sections below describe v0.2 and stay
> valid unless COGNITION.md says otherwise.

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
  scripts/cognition/   cognition_client.gd (HTTP + validation), local_policy.gd, deliberation.gd,
                       dreamer.gd, memory_journal.gd,
                       executive.gd, planner.gd, forecast.gd, traits.gd   (v0.3)
  scripts/construction/ blueprints.gd (data), construction_site.gd, campfire.gd, storage_cache.gd,
                       rain_barrel.gd (v0.3)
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

## Thinking, dreaming and making

```
 awake:  outcomes, detours, salient moments ─► Dreamer (stats, per-target reliability)
 rest:   Dreamer.dream() ─► dream / insight memories ─► ideas [{bp, priority, why}]
 decide: build_candidates() offers plan(idea) · gather(plan=true) · build(site) · craft · store
         each candidate annotated with duration, effects, label
         deliberate(): score ─► shortlist 4 ─► foresight + risk + doubt ─► choice + thoughts
 act:    plan  ─► World.start_site() (validated spot near home/water) | path tiles | bridge span
         build ─► ConstructionSite.perform(): deliver materials, then work ─► World.finish_construction()
         craft ─► tool;  path ─► World.lay_path();  bridge ─► World.build_bridge()
```

* **Deliberation is mirrored**, like scoring: `deliberation.gd` and
  `deliberate()` in `server/cognition.py`. `tests/deliberation_cases.json` is
  checked by both test suites, so the two cannot drift apart silently.
* **Dreaming lives in Godot only.** It needs the agent's live state (tools,
  project, built structures) and must work offline. Its results reach Python
  as `dream` / `insight` events, which are stored but never bias preferences.
* **Ideas are offers, not orders.** A dream never starts work directly. It
  adds a `plan` candidate whose urgency is curiosity plus the idea's
  priority, admissible only while hunger and thirst are under 60 and energy
  is at least 30. Building and crafting are admissible below 75.
* **The world validates every change.** `World.can_build` requires dry land
  and clear ground one tile around the footprint, so a structure can never
  seal a passage or block a door. Bridges only span ponds (unbridged tiles
  keep their collision). Construction sites block movement like the finished
  building will.
* **Persistence:** built objects and unfinished sites are saved like
  observer-placed objects (with `extra.built`), terrain edits as
  `terrain_edits` (path tiles, bridge spans), and the agent's tools, project,
  ideas and dream state with the agent.

## Time, scarcity and progress

* **Clock:** `World` derives the time of day from `elapsed` (`DAY_LENGTH`
  600 s, starting at `START_TIME` 0.3), so saves need no extra state. A
  `CanvasModulate` tints the world, and `World.light` drives the campfire's
  `PointLight2D`. `night_changed` lets agents form memories of nightfall and
  morning.
* **Night is offered, not imposed:** Godot marks rest, explore and inspect
  candidates with `night: true`, and both policies apply the same
  adjustments. Perception shrinks at night unless the agent is within 4
  tiles of a campfire.
* **Scarcity lives in `Interactable`:** `lifetime` and `harvested` make wild
  sources finite. `cultivated` objects never exhaust. `since_tended`
  quarters their regrowth after a day without care, and planted trees also
  grow more slowly when neglected. All of it is saved with the object state.
* **Ambition is a need, not a script:** it enters the urgency of plan, build,
  craft and tend, and the discomfort term of foresight, in both policies.
  `Progression` defines the stages. `Dreamer` adds next-stage ideas when
  ambition is at least 55, and renewal ideas when sources are spent.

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
6. (v0.3) The interrupt from fix 4 abandoned drinking for hunger and eating
   for thirst. With both at or above 88, nothing could complete and a
   130-day save sat in 34,650 abandon loops. **Fix:** the executive
   arbitrates, so an action that relieves any critical need is never
   abandoned, and repeated interrupts suspend interrupting.
7. (v0.3) The per-kind cap from fix 3 counted inspect-only dead bushes, so
   once the five nearest bushes were spent no live bush was offered and ECHO
   stopped eating. **Fix:** inspect-only beliefs have their own quota.

## Outstanding issues

* Construction is single-agent: sites and the project belong to whoever
  planned them. Multiple agents would need shared or claimed sites.
* Stone does not renew. With 20 rocks of 6 stone each there is plenty for
  now, but a very long run will exhaust it.
* In a 60 sim-minute run ECHO reaches Thriving, so the ladder needs further
  stages (trade, a second settlement, a family) to keep ambition meaningful
  over days of play.
* Paths and bridges appear all at once when the work action completes, not
  tile by tile.
* The pack has no bridge, fire-pit or berry art, so bridges, the stone ring
  under the campfire, berries and flowers use procedural placeholders.
* Deliberation estimates the trip back to water or food as straight-line
  distance × 1.25 from the option's location. It can misjudge routes around
  long obstacles.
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
* (v0.3) Pond levels are not drawn on the terrain. The observatory and
  inspector show them.
* (v0.3) Temperature, comfort, safety, wells, irrigation and seasons have no
  world mechanics yet (see COGNITION.md §9).
* (v0.3) The executive lives in Godot only. Python stores its snapshots but
  does not plan. A language-model planner would plug in by proposing goal
  formulations that the GOAP planner then verifies.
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

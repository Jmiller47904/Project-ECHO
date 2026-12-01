# Project ECHO — artificial life prototype v0.4.0-dev

A local desktop artificial-life experiment. ECHO is an autonomous simulated
agent living in a persistent woodland habitat. It perceives, remembers, and
pursues its own needs. It is not a claim of consciousness.

Without a language model, nothing beyond Godot and Python is needed. With one
(v0.4), a **language model makes ECHO's decisions** while the cognition server
is on: either Claude (paid Anthropic API, needs `pip install anthropic` and a
key) or a local Ollama model (free and private). See *Language model* below.

> **Milestone status:** the v0.2 simulation, navigation, cognition, observatory
> and tests are complete and passing, and the Tiny Swords art is integrated
> (see [`godot/assets/tiny_swords/README.md`](godot/assets/tiny_swords/README.md)).
> On top of it: critical deliberation, dreaming, construction (structures,
> tools, paths and bridges) and, in v0.3, **adaptive cognition**: an
> executive with a goal hierarchy, a GOAP planner, resource forecasting,
> personality traits, finite rain-fed water and deadlock prevention. See
> [`docs/COGNITION.md`](docs/COGNITION.md), which starts with the root cause of
> the v0.2 hunger/thirst livelock.

## Quick start (Windows)

1. Install Godot **4.7** (standard build) and Python 3.10+.
2. In PowerShell, from this `project_echo` folder, start the cognition service and leave it running:
   `py -3 server/cognition.py`
3. In the Godot Project Manager, import `godot/project.godot` and press **F5**.
4. The character starts on its own. The observatory shows *online* once Python
   answers. Stop Python at any time and the agent keeps going on its local
   policy, queueing memories until the service returns.

Optional run flags (after `--`, e.g. in Project > Project Settings > Run or from
the command line): `--offline`, `--fresh` (ignore saves), `--no-autosave`,
`--seed=N`, `--python=http://host:port`, `--speed=N`,
`--start-needs=hunger,thirst,energy,curiosity`.

## Language model (v0.4)

Start the server as usual. By default (`--llm auto`) it uses Claude if
Anthropic credentials are present, otherwise a running Ollama, otherwise the
deliberation formula. The first line it prints says which one decides.

```
# Claude: one-time setup
py -3 -m pip install anthropic
$env:ANTHROPIC_API_KEY = "sk-ant-..."        # or: ant auth login
py -3 server/cognition.py --llm claude      # default model claude-opus-5-5, effort low

# Local model with Ollama (https://ollama.com): one-time setup
ollama pull llama3.1:8b
py -3 server/cognition.py --llm ollama      # --model <name> for another model

py -3 server/cognition.py --llm none        # the deterministic formula only
```

* **What the model decides:** every action. It sees ECHO's needs, health,
  inventory, forecast, goal hierarchy and plan, recent memories, its own
  stored lessons, and the numbered options Godot verified as feasible, each
  with the formula's score and foreseen risks as advice. It answers in a
  strict JSON schema: one option index, an optional goal to focus on, and a
  short train of thought. It can only pick an offered option, and Godot
  checks the answer again.
* **What else it does:** when ECHO dreams, the model reflects on recent
  experience. It writes a dream, up to 3 lessons (stored in SQLite and
  shown to it in later decisions) and up to 2 project ideas (accepted only
  for known blueprints). Its goal focus steers the executive for 2 minutes,
  but immediate survival goals still come first.
* **The world waits for it:** while a model decides, the simulation is held
  still (the observatory shows *thinking… (world held)*). Every action is
  therefore the model's own choice, and simulation speed depends on how
  fast the model answers.
* **It never stalls ECHO:** if the model errors, declines, answers with
  something that was not offered, or takes over 90 s, the formula decides
  instead, and the reply records why.
* **Cost (Claude):** each decision sends about 2,000 tokens of context. With
  Claude Opus 5.5 at low effort that is roughly $0.01–0.03 per decision, and
  ECHO makes about 10 decisions per sim-minute. Server-side refusal fallbacks
  are enabled, so a declined request is retried on a fallback model.

## Observer controls

The observer can change the world but cannot command ECHO.

| Control | Action |
|---|---|
| Space | pause / resume |
| 1 – 5 | 0.5×, 1×, 2×, 4×, 8× speed |
| WASD / arrows, right or middle drag | pan camera |
| Mouse wheel | zoom around the cursor |
| F | follow ECHO on / off |
| Q | inspect tool: click an object or ECHO to see its metadata |
| B / T / R / P | place a berry bush / tree / rock / 2×2 pond (green = valid) |
| Esc | back to the inspect tool |
| F5 / F9 | save snapshot / restore snapshot |
| Overlay checkboxes | perception, path, destination, discovered (ECHO's beliefs), explored, collision |

v0.1's *S* to save moved to F5 because S now pans the camera. Placed objects
are **not** announced to ECHO; it learns about them only by perceiving them.

## The habitat

A 56×40-tile island (64 px tiles) generated deterministically from a seed, so
object IDs such as `whispering_woods/tree-07` are stable across runs. It has
seven named regions: Spawn Clearing (shelter and a small spring), Whispering
Woods, Mirror Pond, Stone Ridge, Berry Meadow, Reed Pond and Far Grove. Wild
woodland surrounds them, with meandering dirt paths, flowers and a
noise-shaped coastline. Regions are plain data in `world_layout.gd`.
Appending one adds an area without disturbing existing IDs.

Functional objects (all `scenes/resources/*`, `scenes/buildings/*`):

| Object | Actions | Behaviour |
|---|---|---|
| Berry bush | eat, gather, inspect | 3 berries, +1 per 30 s, visible berries, dulls when empty |
| Tree | gather (wood), inspect | 4 wood, slow regrowth, shows a stump when empty, always blocks |
| Pond | drink, inspect | deep water is solid; drink from walkable shore cells |
| Rock | gather (stone), inspect | obstacle, 3 stone, very slow regrowth |
| Shelter | rest, inspect | door on the south side; resting inside restores 1.95× and stores carried wood and stone |

Each object exposes one metadata record through `describe()`, shared by
perception, the observatory and Python: `id, kind, label, resource, x, y,
available, quantity, capacity, actions, region, placed`.

## How ECHO works

* **Needs:** hunger, thirst, energy and curiosity on a 0–100 scale, with the
  same rates as v0.1, plus **ambition**. Ambition rises slowly whatever ECHO
  does, and only lasting achievement satisfies it: building, crafting,
  planting, tending, reaching a new stage of life. Godot is authoritative.
* **Day and night:** a day lasts 10 sim-minutes and the world starts in the
  morning. About 38% of each day is night. The world dims, ECHO sees only
  60% as far (unless it is near its campfire, which glows), staying awake
  tires it 1.5× faster, sleep becomes urgent, and wandering or inspecting in
  the dark is half as attractive.
* **Finite nature, renewable living:** wild sources run out for good. A wild
  bush gives 8 berries in all and then withers, a tree gives 6 cuts and
  stays a stump, and a rock gives 6 stone. Every second cut of a tree also
  yields a seed. ECHO can plant **berry patches** (from berries) and
  **saplings** (from seeds), which grow into trees in half a day. Planted
  things never run out but regrow at a quarter of the speed unless ECHO
  **tends** them at least once a day.
* **Stages of life:** Surviving → Settling (a campfire and a tool) →
  Sustaining (2 berry patches and 2 saplings) → Thriving (a house, a
  storage cache and a path). When ambition is high, dreams aim at what the
  next stage still lacks. Dreams also notice nature running out ("the wild
  berry bushes are dying out; I must grow my own food").
* **Perception:** a 5.5-tile radius. Discovering an object creates a memory
  ("Discovered a berry bush in Berry Meadow", "Located a water source").
  Entering a new region creates "Explored an unfamiliar area: …".
* **Spatial memory:** known objects with the last-seen state, which can be
  stale, so a remembered bush may turn out to be empty, plus visit counts,
  seen and visited tile maps, and regions visited.
* **Decisions:** Godot builds candidate actions from what ECHO *believes*,
  checks each one for reachability, and sends them to Python. Python chooses
  one. Godot accepts it only if the request ID matches, the reply is fresh, and
  the action was actually offered. Otherwise the local policy decides. Both
  policies use `urgency × affordance − 1.5 × distance + 9 × experience`.
  Survival drives escalate above 55, a pressing need with no known source
  offers a **search**, and a critical need (≥ 88) interrupts any activity
  that relieves *no* critical need. Drinking is never abandoned because
  hunger is also critical (that rule livelocked v0.2).
* **Executive and planning (v0.3):** every decision, ECHO forecasts its water
  and food from its beliefs. It forms goals from immediate to long-term
  ("Establish reliable access to water because the pond near home will run
  out in ~6 min"), plans them with bounded GOAP (make a canteen → fill it;
  build a rain barrel; plant a berry patch; search unexplored land), and
  gives the candidates that carry out the plan a bounded bonus. It blacklists
  targets that fail (until it sees them usable again or the terrain
  changes), bans strategies that keep failing so it tries another, and
  catches interrupt thrash, stalls, goal oscillation and pointless idling. A
  decision that never comes back falls to the local policy after 4 s.
* **Personality (v0.3):** 11 bounded traits (curiosity, creativity,
  adaptability, persistence, risk tolerance, resourcefulness, patience,
  planning, learning, self-preservation, industriousness). Each one changes
  concrete parameters, and they drift slowly and within bounds through
  defined experiences.
* **Water (v0.3):** ponds hold a finite level that seepage and rain refill.
  Rain comes and goes with the weather. A **canteen** carries 3 drinks and a
  **rain barrel** collects rain near home. **Health** falls while a need is
  at its limit and slows ECHO down, but never kills it.
* **Critical thinking:** after scoring, ECHO examines its four best options in
  depth. It foresees its needs after the trip and the action, judges the risk
  of hunger or thirst going critical before it could get back to water or
  food, doubts places that have failed it, and weighs its commitment to the
  current project. It then explains itself as a *train of thought* ("Ruled
  out surveying 40,12: thirst would reach 93 before I could get back to
  water", "Decided to drink at the pond …"), shown in the observatory.
* **Dreaming:** when ECHO rests after enough new experience (sooner under a
  roof), it dreams. It replays salient moments, forms insights ("I cannot
  count on the bush at 12,30") and turns recurring hardship into **ideas**:
  a campfire after resting on bare grass, an axe after chopping by hand, a
  berry patch when food is far, a bridge after walking around the same pond.
  A project that stalls for 15 sim-minutes is given up.
* **Creating:** ideas are offered as *plan* candidates and chosen like any
  other action, only while survival needs are under control.
  * *Structures* (campfire, storage cache, house, berry patch) get a site
    chosen near home (the house near water). ECHO delivers materials over
    several trips, then works until it's finished.
  * *Tools* are crafted from carried materials. The axe and pickaxe gather
    faster and yield double; the basket carries +3 of each material.
  * *Paths* are laid toward a place ECHO walks to often, and are 25% faster
    to walk.
  * *Bridges* span a pond ECHO keeps detouring around.

  Surplus materials go into the shelter or a storage cache, and projects draw
  on them.
* **Movement:** an AStarGrid2D path on a 32 px grid, smoothed, then followed
  through `move_and_slide()` with collision. Stuck detection, up to three
  re-plans and route timeouts end in a recorded failure ("Attempted to reach
  an inaccessible …"). ECHO never teleports.

## Persistence

* **Godot world:** `user://echo_world_v2.json`, saved every 10 s, shortly after
  changes, and on close. It holds object states by ID, placed objects, ECHO's
  needs, inventory, spatial memory, journal and **unsent events**. A v0.1 save
  is migrated automatically, keeping the identity, needs and queued events.
  The manual snapshot is `user://echo_snapshot.json`; restoring reloads the
  scene from scratch.
* **Python / SQLite:** `server/echo.sqlite3` (tables observations, episodes,
  places, decisions, and in v0.3 `executive`, which keeps the goal, plan,
  forecast and alerts for the last 2,000 decisions per agent). Episodes now hold both outcomes and perceptual memories,
  with a note. Only outcomes shape preferences.
* **To reset the experiment,** stop both programs and remove both the
  database (including `-wal`/`-shm`) and the Godot user saves (Project > Open
  User Data Folder).

## Inspect memories

```
Invoke-RestMethod http://127.0.0.1:8765/health
Invoke-RestMethod 'http://127.0.0.1:8765/memory?agent=echo-01' | ConvertTo-Json -Depth 8
```
`/memory` returns places, the 30 most recent episodes (with `kind` and `note`),
row `counts`, the latest `executive` snapshot (goal, plan, forecast, alerts,
traits) and a `goal_history` histogram.

## API contract (backward compatible with v0.1)

`POST /observe` takes `{agent, request_id, needs, position, visible, candidates, events, inventory?, goal?, tools?, project?, rates?, clock?, stage?}`.
`needs` may include `ambition` (it defaults to 0 for older clients). A
candidate may carry `night: true`, which adds sleepiness to rest and halves
the appeal of exploring and inspecting. `tend` is a new action.
A candidate has `action, target, distance, x, y` and optionally
`affordance, kind, resource, need`, plus the deliberation hints `duration`
(seconds), `effects` (expected change per need), `label`, `plan` (gathers
for the active project), `project` and `priority` (for `plan`). Actions are
`eat, drink, rest, explore, search, gather, inspect, store, plan, build,
craft`. An event has `id, action, target, success` and optionally `kind`
(`outcome`, `memory`, `interrupted`, `dream`, `insight` or `thought`), `note`,
`sim_time`, `needs`, `x`, `y`. The response is
`{request_id, action, target, goal, reason, thoughts, expires_in, ack}`.
v0.3 adds optional `decision_id`, `traits` (0–1 floats) and `executive`
(a snapshot dictionary) to the request, a candidate `goal_bonus` (0–40,
added to urgency) and `goal` (text for the train of thought), the action
`fill`, an event `code` (failure class) and `decision`, and `decision_id`
in the response. Risk is scaled by `1.5 − risk_tolerance`, which is 1.0 when
traits are absent.
Clients that send none of the new fields get the same behaviour as before:
missing effects default to the action's standard effect. Godot treats
`thoughts` as display text (at most 8 strings of 200 characters).

## Tests

```
py -3 -m unittest discover -s tests -v
powershell -ExecutionPolicy Bypass -File tools\run_all_tests.ps1 -Godot "<path>\Godot_v4.7.2-stable_win64_console.exe"
```
The script runs the Python tests, the Godot scenario suite
(`godot/tests/test_runner.tscn`) offline with a 60-sim-minute survival run, an
online run against a throwaway database, a service restart, and a run where
Python is killed mid-simulation. The latest transcript is in
[`TEST_RESULTS.txt`](TEST_RESULTS.txt). Architecture notes, outstanding issues
and next steps are in [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

The service is for trusted local use only: no authentication, no TLS, and the
database has no retention limit.

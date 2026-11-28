# Project ECHO — artificial life prototype v0.1

A local desktop artificial-life experiment inspired by the supplied Godot reference. ECHO is an autonomous simulated agent, not a claim of consciousness. No cloud service, paid API, or external Python package is needed.

## Quick start (Windows)
1. Install Godot 4.x (standard build) from https://godotengine.org/download/windows/ and Python 3.10+ from https://www.python.org/downloads/ (enable Add Python to PATH).
2. Extract this ZIP. Open PowerShell in the extracted `project_echo` directory.
3. Run `py -3 server/cognition.py` and leave the terminal open. On macOS/Linux use `python3 server/cognition.py`.
4. In Godot Project Manager select Import, select `godot/project.godot`, and open the project. Press F6 with world.tscn open or F5 to run the main scene.
5. The character starts autonomously. The observatory should show Python online after a successful decision request. If Python is stopped, Godot uses local decisions and queues completed actions for eventual delivery.

Controls: click an empty grass cell to plant berries; Space pauses/resumes; 1/2/3 select 1x/2x/4x simulation speed; S saves. Character movement is automatic. Resource cells are walkable interaction locations; trees block the grid. The art is procedural placeholder geometry, not the reference's sprite assets. The field is 22 x 19 tiles.

## Implementation
- Godot is authoritative over needs, world state, movement, pathfinding, perception (five-cell radius without occlusion), resource consumption/regrowth, and action execution. It offers only reachable action candidates. Exploration chooses an unvisited nearby cell when possible.
- Python uses HTTP on loopback port 8765; its policy ranks offered actions by need, travel distance and average success/failure associated with a target. This is a simple experience-based preference, not neural learning or LLM reasoning. The simulator validates request IDs, response age, offered action/target, path and resource availability. Proposed actions are not executed as code.
- SQLite tables: observations (state snapshots), episodes (completed outcomes), places (last observed resource state), decisions (proposed actions and rationale). Agent IDs scope each table. Episode and request IDs deduplicate replays. Local spatial memory supplies Godot's candidates; SQLite's episode history affects Python's policy. The database's place records are currently inspectable rather than imported back into Godot.
- Godot stores its local world state under `user://echo_world.json` approximately every 5 seconds and after interactions and outcomes. Saves include the last reached cell, needs, resources, known/visited cells and queued events. A running action is not resumed on reload; the agent decides again. The Python database defaults to `server/echo.sqlite3` and is created on launch.
- The service is intended only for trusted local development. There is no authentication or TLS, and the database grows without retention limits. Offline events are queued in the save; no guarantee against disk failure or abrupt process termination.

## Inspect memories
In another PowerShell terminal:
```
Invoke-RestMethod http://127.0.0.1:8765/health
Invoke-RestMethod 'http://127.0.0.1:8765/memory?agent=echo-01' | ConvertTo-Json -Depth 8
```
Or use Python's built-in sqlite3 module or a SQLite browser to inspect the database after launch. To reset the experiment, stop both programs and back up/remove both the database (including any -wal/-shm files) and the Godot user save. Godot Editor: Project > Open User Data Folder. Do not delete only one if you want a clean experiment.

## API contract
`POST /observe` accepts `{agent, request_id, needs, position, visible, candidates, events}`. Each need is 0–100; a candidate has `action`, `target`, `distance`, `x`, `y`. Visible records have `id`, `kind`, `x`, `y`, `available`. Outcome records have `id`, `action`, `target`, `success` and optional details. Response: `{request_id, action, target, reason, expires_in, ack}`. `GET /memory?agent=echo-01` exposes last-seen places and up to 30 recent episodes. `GET /health` is a liveness check. No external actions are supported.

## Verification
Run `python -m unittest discover -s tests -v` from the project root (or `py -3 -m unittest discover -s tests -v` on Windows). Six Python tests passed during packaging, including real loopback HTTP, persistence/replay, agent isolation, validation, thirst priority, and learned preference. See TEST_RESULTS.txt.

Godot is not installed in the packaging environment, so the Godot script has not been parsed or run by the actual engine. First-run editor validation and end-to-end testing on a Godot installation remain necessary. Check the Godot Output panel for errors, verify that needs change, watch the character consume a resource, stop/restart Python, and reopen both to verify world/episode persistence.

## Next milestones
1. Verify Godot execution; split world, agent, interaction and observer scripts; add actual sprite animations and scene-based resource nodes.
2. Add survival consequences (health, sleep, starvation), more wants and preferences; a robust needs policy with critical thresholds, bounded retries and action timeouts.
3. Expand semantic and autobiographical memory, memory retrieval and decay, decision/outcome correlation, and a journal UI.
4. Add optional local or hosted language model with structured proposals restricted to available actions. Use it for long-horizon goals, conversation and reflection, not per-frame movement.
5. Expand the environment with weather, day/night, inventory, shelter, other agents and relationships; compare baseline behavior to memory-enabled and model-enabled agents.

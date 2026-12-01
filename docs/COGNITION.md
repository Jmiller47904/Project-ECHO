# ECHO v0.3 cognition: root cause and adaptive architecture

> **v0.4:** a language model (Claude or Ollama) can make the decisions and
> reflect at dream time. See §10. Everything below still applies: the
> executive, planner and formula prepare the options and advice the model
> chooses from, and take over whenever it is unavailable.

## 1. The stuck-agent incident

### What was observed

The autosave `echo_world_v2.json` (130 sim-days, kept as
`tests/fixtures/deadlock_save.json`) shows ECHO at hunger 100, thirst 100 and
energy 0. `godot.log` holds **34,650** consecutive lines of
`✗ Abandoned rest because thirst became critical`, preceded by long runs of
`✗ Abandoned drink because hunger became critical`. It never ate again after
day 88, and from day 88 onward it achieved nothing at all.

### What it was *not*

Water had not run out. In v0.2 `WaterSource.available()` always returned
`true`, and all four known ponds were reachable, the nearest 4 tiles away.
Wild **food** was finite, and that set things in motion, but the agent still
knew 11 live bushes 17–27 tiles away.

### Root cause 1 (the deadlock): cross-cancelling critical interrupts

`EchoAgent._check_critical_interrupt()` ran every physics frame while moving
or acting:

```
for [need, relief] in [[thirst, drink], [hunger, eat]]:
    if need >= 88 and current action != relief: abandon it
```

When **both** needs were at or above 88, every action was abandoned on its
first frame. Drinking was abandoned because hunger was critical, eating
because thirst was critical, and resting for both reasons. Nothing could ever
complete, so the needs rose to 100 and stayed there. The abandoned actions
were logged as kind `interrupted`, which both policies exclude from learning
by design. Each new decision was therefore identical to the last, and nothing
detected the repetition.

### Root cause 2 (how it got there): candidate starvation by dead sources

`build_candidates()` offered at most 5 known objects per kind (the v0.2 fix for
"ponds drowned out by rocks"). It counted every belief that offered *any*
action. A spent bush still offers `inspect`. In the saved state, the five
nearest known bushes were all exhausted, so the five berry-bush slots went to
inspect-only dead bushes and **no `eat` candidate was ever offered**. The
agent fell back to `search` for food, wandered near dead bushes until hunger
reached 88, and from there root cause 1 locked it in.

### Contributing factors

| Factor | Effect |
|---|---|
| Purely reactive drives | Food 20 tiles away only won once hunger was near critical (linear 1.5/tile distance penalty against a drive that escalates only above 55), so there was no slack when trouble began. |
| No loop detection | 34,650 identical decisions went unnoticed. |
| `interrupted` excluded from learning, with nothing else watching | Correct for preferences, but no other system took up that failure. |
| No consequence of neglect | Needs saturated at 100 with no health cost, so a stuck agent looked "alive". |
| Construction cut off | Projects need hunger and thirst below 60, so the berry-patch idea it had dreamed of could never be planned. |

### Fix verification

Resuming the fixture with v0.3 code (offline, 4×): ECHO drinks at the near
pond, walks 24 tiles to a live bush and eats. It sets the goals "carry a food
reserve" and then "maintain food reserves", and plants two berry patches,
with **zero** abandoned actions. The scenario test
`the deadlocked save recovers` keeps this as a regression test.

## 2. Decision lifecycle (v0.3)

```
 sense() ───────────────► known (beliefs) ─► Executive.on_perceive (blacklist expiry, learned regrowth)
   │ every 0.25 s          + weather observed (rain fraction)
 _decide()
   ├─ decision_id = Executive.new_decision_id()
   ├─ Executive.think():  Forecast ─► goal hierarchy ─► arbitration ─► GOAP plan ─► goal ideas
   ├─ build_candidates(): beliefs ─► reachability ─► filter_blocked ─► search/frontier ─► annotate (goal_bonus)
   │                      ─► _annotate (duration, effects, label, trait affordances)
   └─ CognitionClient ── POST /observe {…, decision_id, traits, executive} ─► Python deliberate()
                          └─ timeout / offline / invalid ─► LocalPolicy (same formula)
 start_action()  (action carries decision, step, goal_need)
   moving/acting: Executive.should_interrupt()  ◄── critical-need arbitration
   arrival: Interactable.can_perform() on real state ─► perform() ─► result {success, note, code}
 _finish(success, note, kind, code)
   ├─ journal event {decision, code}  ─► Python episodes (SQLite)
   └─ Executive.on_outcome(): failure classification, blacklists, strategy bans, loop monitors, trait development
```

Godot still owns all physical state. Python still chooses only among offered
candidates. The executive adds two things: it removes candidates that keep
failing, and it adds a bounded `goal_bonus` (0–40) to the candidates that
carry out its plan. Both policies treat that bonus as extra urgency, so
deliberation, foresight and risk still apply to every choice.

## 3. Layers

| Layer | Where | What it does |
|---|---|---|
| Perception | `EchoAgent.sense()` | Radius 5.5 tiles (×0.6 at night away from a fire). Knowledge comes only from perception or the agent's own construction, and beliefs go stale. New in v0.3: water levels, rain, and regrowth rates learned from repeated sightings. |
| Homeostasis | `Needs` | Hunger, thirst, energy, curiosity and ambition as before, plus **health**: it drops while hunger or thirst is at 100 or energy at 0, recovers while all are comfortable, and slows movement (vitality 0.55–1.0). It never kills. |
| Executive | `Executive` | Goal hierarchy, arbitration with hysteresis, interrupt arbitration, blacklists, strategy bans, loop monitors, decision ids. It runs on every decision, including in critical states. |
| Planning | `Planner` | Bounded GOAP (A*) over a symbolic state derived from beliefs. Each goal has alternative formulations. Steps carry preconditions, effects, duration, travel, energy, risk, materials, tools, completion and failure conditions. |
| Forecasting | `Forecast` | Reserves near home and in total, inflow, demand, time to depletion, confidence and trend, for water and food. |
| Deliberation | `deliberation.gd` / `cognition.py` | As in v0.2, plus `goal_bonus` and risk scaled by risk tolerance. Still mirrored, and the shared fixture now has 12 cases. |
| Personality | `Traits` | 11 bounded attributes, each of which feeds concrete parameters (section 7). |

## 4. Goals

Goals are generated fresh on each decision from needs, the forecast, traits
and life stage. Conditions refer to the planner's symbolic state.

| Level | Goal | Raised when | Formulations (alternatives) |
|---|---|---|---|
| immediate | Quench thirst / Satisfy hunger | need ≥ `72 − 30·self_preservation` | thirst_ok / hunger_ok |
| short | Locate a water source / food | forecast `none` | know_water ≥ 1 / know_food ≥ 1 |
| short | Carry a food reserve | food `far`/`short`/`critical` | berries ≥ 2 |
| short | Carry water | has canteen and water not `secure` | water ≥ 2 |
| medium | Establish reliable access to water | water `short`/`critical`/`far`, or `watch` and falling | barrel · canteen+water · one more known source · barrel+canteen |
| medium | Maintain food reserves | food `short`/`critical`/`far`, or ≥ 2 dead bushes | one more berry patch · full basket · one more known bush |
| long | Develop a sustainable habitat | once settled | parent: spawns water/food reliability as **subordinate** goals while no barrel exists or fewer than 2 patches |
| long | Expand known territory | under 70% explored | explored_more |

**Arbitration:** immediate goals always pre-empt other levels. Otherwise the
active goal is kept unless another goal beats it by `hysteresis` (4–18,
persistence). A goal with no feasible plan is blocked for a cooldown and the
next one is tried, up to 3 per decision.

**Projects from goals:** when a plan's first step is a project (make a
canteen, build a rain barrel, plant a berry patch), the executive adds an
*idea* marked `goal: true`. The existing pipeline (plan candidate, site
choice, deliveries, work) then carries it out. Goal ideas bypass the
"explore before settling" gate.

## 5. Action schema (`Planner.ACTIONS`)

| Step | Pre | Effect | Maps to candidates |
|---|---|---|---|
| drink_source | know_water ≥ 1 | thirst_ok | drink at pond / barrel |
| drink_carried | water ≥ 1, canteen | thirst_ok, water −1 | drink canteen |
| fill_canteen | canteen, know_water ≥ 1 | water = cap | fill |
| eat_source / eat_carried | know_food / berries | hunger_ok | eat at bush / inventory |
| gather_berries | know_food ≥ 1 | berries +1 | gather food |
| craft_canteen | no canteen, slot free, trees known | canteen | plan idea:canteen, gather(plan), craft |
| build_barrel | no barrel, slot free, trees and rocks known | barrel | plan idea:rain_barrel, gather(plan), build |
| plant_patch | slot free, food known | patch +1 | plan idea:berry_patch, gather(plan), build |
| explore_water / explore_food / explore_land | land unexplored | know_* +1 / explored | search (need) / explore |

Cost = work + travel (from belief distances) + energy + risk + materials ×
`material_weight` + per-step cost (patience). Search depth, node budget
(120–600) and a 4 ms wall-clock limit bound every search. A* never adds a
step that does not change the state. A plan for 4 formulations at depth 9
takes well under the test's 8 ms limit.

**One project at a time:** the planner models the project slot, so it never
plans a second build while one is under way.

## 6. Deadlock prevention

| Condition | Mechanism |
|---|---|
| Critical needs cancel each other | `should_interrupt`: an action that relieves *any* critical need is never abandoned. Otherwise the most severe need interrupts once, and a 30 s commitment bonus (+15) goes to its relief. |
| Interrupt thrash | 3 interrupts within 20 s suspend interrupting for 20 s (alert `interrupt_loop`). |
| Depleted target picked again | Code `depleted` blacklists the whole target at once. The entry expires when perception sees it usable again, or after the cooldown (90 s × (1.5 − adaptability)). |
| Unreachable destination | Codes `unreachable`/`stuck` blacklist the target until the nav grid changes (`NavGrid.revision`) or the cooldown ends, on top of the existing 45 s `unreachable_until`. |
| Same action keeps failing | After `fail_threshold` (1–4, adaptability and persistence) failures in 3 min → blacklist, plus alert `repeated_failure`. |
| Building without materials | Code `no_materials`/`precondition` → blacklist for a cooldown. |
| A plan step keeps failing / identical failed plans | After `strategy_patience` (1–3) failures, ban that step for that goal (120 s × adaptability factor). The next plan uses another formulation (alert `strategy_failed`). |
| A step that cannot be carried out | No offered candidate matches it for 3 decisions → ban the step. |
| Nothing works (stall) | 6 failures in a row → ban the current step and give a 30 s exploration bonus (+14). This is a planned fallback, not random motion (alert `stall`). |
| Cycling between goals | 4+ switches within 90 s between at most 2 goals → lock the active goal for 30–90 s (alert `oscillation`). |
| Standing still to no effect | 10 decisions in the same place, none intentional (rest, plan, craft, eat, drink, build, tend, inspect, store) and none successful → exploration fallback (alert `stationary`). Intentional rest never trips this, and a test covers it. |
| Decision never returns | `THINK_TIMEOUT_MS` 4 s of real time → `CognitionClient.force_local()` cancels the request and the local policy decides. Late replies are ignored. |
| Tracing | Each decision has an id (`echo-01-dN`) that travels with the action into the outcome event and to Python (`decisions`, `executive`). |

Every alert becomes an *insight* memory ("Caught myself abandoning everything
I start …"), so it reaches SQLite and the observatory.

## 7. Attributes

| Attribute (default) | Behavioural consequence |
|---|---|
| curiosity (0.60) | frontier options per decision 1–3; explore/inspect/search affordance 0.7–1.2; priority of *Expand territory* |
| creativity (0.55) | goal formulations the planner weighs, 1–4 |
| adaptability (0.50) | failures tolerated before blacklisting; all cooldowns × (1.5 − a) |
| persistence (0.55) | goal bonus × (0.7–1.3); hysteresis 4–18; strategy patience 1–3; oscillation lock length |
| risk_tolerance (0.45) | deliberation risk × (1.5 − rt), on both sides |
| resourcefulness (0.55) | planner material weight (1.5 − r) |
| patience (0.50) | planner per-step overhead 3 × (1 − p) |
| planning (0.55) | plan depth 3–9; node budget 120–600; forecast horizon |
| learning (0.50) | rate of learned regrowth trust; scale of every trait change |
| self_preservation (0.60) | immediate-goal threshold (72 − 30·sp); forecast horizon; survival goal priorities |
| industriousness (0.55) | plan/build/craft/tend affordance 0.8–1.2; habitat goal priorities |

**Development** happens only through `Traits.develop()` on defined
experiences. Recovering after an alert raises adaptability (+0.01). Giving
up a hopeless target lowers persistence (−0.004). A near collapse (need ≥ 95,
at most every 5 min) raises self-preservation (+0.01). A foreseen shortage
resolved raises planning (+0.006). Exploration that pays off raises curiosity
(+0.004). A finished project raises industriousness (+0.006). A long errand
ending in a critical need lowers risk tolerance (−0.006). Each step is scaled
by `0.5 + learning`, clamped to [0.05, 0.95] and to within ±0.2 of the
value at birth. History is saved.

## 8. Water as a real, scarce resource

* **Ponds** hold 6 drinks per tile (spawn pond 24, Reed 54, Mirror 90). They
  refill by seepage (0.06/min per tile) and rain (0.5/min per tile). A pond
  drunk faster than it refills runs dry and refuses with code `depleted`.
  Older saves load with full ponds.
* **Rain:** each 150 s window rains with probability 0.2, decided by a hash
  of the seed and window. It is deterministic and needs no save state. The
  agent is not told the schedule. It learns how often it rains (`rain_seen /
  time_seen`) and uses that to forecast rain-fed supply. Rain tints the
  world.
* **Canteen** (tool, 2 wood): `fill` at a pond or barrel carries 3 drinks;
  drinking from it relieves 80%.
* **Rain barrel** (structure, 4 wood + 1 stone, near home): fills at 3/min
  while raining, holds 8, offers drink and fill.

These give the planner real, physically checked ways to respond to
scarcity. It can switch ponds (blacklist plus belief update), carry water,
collect rain, or search for new sources. The forecast decides which matters
and when.

## 9. Not implemented (honest scope)

* **Temperature, comfort, safety and hazards:** no world mechanics exist for
  them yet, so needs for them would be decorative. `Needs` and the forecast
  are the extension points.
* **Wells, groundwater, irrigation and relocation:** no terrain mechanic
  supports digging or water transport. "Relocation" remains the existing
  house-near-water idea from dreams, not a planner step.
* **Weather beyond rain:** no seasons, droughts or storms. Drought could be
  added by lowering `RAIN_CHANCE` for a range of windows.
* **Python is not a planner:** strategic state lives in Godot, which needs
  live world state and must work offline, as Dreamer does. Python stores
  every executive snapshot (`executive` table, last 2,000 per agent) and
  returns the latest plus a goal histogram from `/memory`.
* **Pond levels have no visual yet** beyond the observatory and inspector.
  The terrain tiles do not change as a pond drains.

## 10. Language-model cognition (v0.4)

### Why the server seemed unable to decide

Its history from the live session (12:02–12:06, about 3 decisions per real
second) showed that it answered every request. The agent, however, was on a
survival treadmill at day 200: energy 0, health 0, every errand about 40
sim-seconds long. Hunger rose by about 31 on each round trip while a meal
removed 45, and on each cycle deliberation picked a shelter rest at hunger 88
that the executive abandoned on its first frame. Two server problems added to
it: each decision re-aggregated all 46,737 episodes (about 85 ms) and stored the full
17 KB request, which is why `echo.sqlite3` reached 643 MB.

Fixes: while hunger or thirst is critical and relief exists, the executive
offers only relief (`Executive.annotate`), so deliberation (formula or LLM)
can no longer pick something that is abandoned at once. Experience is now a
running sum (`target_stats`, seeded once from existing episodes), and
observations store only the situation, without the candidate list. Existing
rows are kept.

### Flow

```
Godot _decide -> executive + candidates + memories + forecast -> POST /observe
  CognitionClient: LLM mode? hold the world (tree paused; client and observatory keep running)
Python Brain.observe
  phase 1 (short transaction): events, idempotency, experience, stored lessons
  phase 2 (no lock): deliberate() -> advice per option -> Mind.decide() (strict JSON schema)
          ok -> mode "llm", focus, thoughts      error/invalid -> mode "fallback" (formula's choice)
  phase 3: store decision + executive snapshot
Godot: validate (request id, age, offered) -> release the world -> start_action; focus -> Executive.set_focus
At dream time: Dreamer (local) + POST /reflect -> Mind.reflect -> dream, lessons (SQLite), ideas (validated in Godot)
```

### Safeguards

| Risk | Guard |
|---|---|
| The model invents an action | The schema enum admits only offered indices, the server validates again, and Godot accepts only an offered (action, target). |
| The model is slow or down | It has a 90 s real-time watchdog in the client, which runs while the world is held. The formula fallback runs on the server, and the local policy on the client. |
| The world never resumes | Every response path, error and watchdog releases the hold. An observer pause is kept separately. |
| Bad ideas from dreams | Only known blueprints are accepted (not paths or bridges, which need a place), with no duplicates, no tools already owned, and priority clamped to 0–30. |
| Focus overrides survival | Immediate goals always come first, and an unknown goal key is ignored. |
| Prompt bloat | Memories (12), lessons (6), goals (6) and option labels are all truncated. |

Providers live in `server/llm.py`. `ClaudeMind` uses the official SDK
(`client.beta.messages.create` with structured outputs, adaptive thinking at
the chosen effort, a cached system prompt and `fallbacks: "default"`).
`OllamaMind` uses Ollama's `/api/chat` with a JSON-schema `format`.
`tests/test_llm.py` covers both with fakes. No real model was available when
this was written, so live model quality is untested.

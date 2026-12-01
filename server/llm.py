"""Language-model minds for ECHO: Claude (Anthropic API) or a local Ollama model.

The LLM is given ECHO's situation as Godot reports it (needs, health,
inventory, forecast, goal hierarchy, recent memories, its own long-term
reflections) and the list of actions Godot has already verified as feasible.
It must answer in a fixed JSON schema: which offered action to take, which
goal to focus on, and a short train of thought. It cannot invent actions:
the schema only admits the indices of offered candidates, and Godot checks
the answer again.

Two jobs use it:
  * decide()   pick the next action (called for every decision)
  * reflect()  turn recent experience into insights and project ideas
               (called when ECHO dreams at the end of a rest)

Providers:
  ClaudeMind  official `anthropic` SDK; credentials from ANTHROPIC_API_KEY or
              `ant auth login`. Uses structured outputs and server-side refusal
              fallbacks.
  OllamaMind  a local Ollama server (stdlib HTTP), structured outputs via the
              `format` JSON schema. Free and private.
"""
import json
import time
import urllib.error
import urllib.request

DEFAULT_CLAUDE_MODEL = 'claude-opus-5-5'
DEFAULT_OLLAMA_MODEL = 'llama3.1:8b'
DEFAULT_OLLAMA_URL = 'http://127.0.0.1:11434'
MAX_THOUGHTS = 4
MAX_TEXT = 200


class LLMError(Exception):
    """The model could not produce a usable answer; the caller falls back."""


# --- prompts ---------------------------------------------------------------

DECIDE_SYSTEM = """You are the mind of ECHO, an autonomous creature living alone in a 2D woodland simulation. You decide what ECHO does next.

How the world works:
- Needs run from 0 to 100. Hunger and thirst rise steadily; at 100 they damage health. Energy falls while awake (faster at night) and is restored by resting, best in a shelter or by a campfire. Curiosity and ambition rise slowly and are satisfied by exploring and by making lasting things.
- Health falls while hunger or thirst is at 100 or energy is at 0, and slows ECHO down. It recovers only while hunger and thirst are below 70 and energy is above 20.
- Wild berry bushes, trees and rocks run out for good. Ponds hold a finite level that seepage and rain refill. Planted berry patches and saplings never run out if tended. A canteen carries water; a rain barrel collects rain.
- Travel takes time, and needs keep rising on the way. A distant source can be a trap when a need is already high.
- If hunger or thirst reaches 88, any action that relieves neither is abandoned at once, so do not choose such an action while either is that high.

How to decide:
- You may choose ONLY one of the numbered options. Each is feasible as far as ECHO knows; the world checks it again when ECHO arrives.
- Each option shows a heuristic score and the risks a fast planning system foresaw. They are advice, not orders: overrule them when you see something they miss, such as an approaching shortage, a goal that matters more, or a pattern of failures.
- Keep ECHO alive first. Then act on the current goal and plan, think ahead about scarcity, and pursue curiosity and ambition when it is safe.
- Avoid repeating what has just failed. Prefer options that make progress.
- You may name one of the listed goals as the focus for the next while ("" to leave the executive's choice).

Answer only in the required JSON. Thoughts are ECHO's own brief inner voice in the first person (at most 4, each under 25 words). The reason is one sentence."""

REFLECT_SYSTEM = """You are the dreaming mind of ECHO, an autonomous creature living alone in a 2D woodland simulation. ECHO has just rested. Look back over its recent experience and its situation, and consolidate them.

Write:
- dream: one or two sentences in the first person, a dream that replays what mattered most.
- insights: up to 3 durable lessons or beliefs about the world or ECHO's habits, each one sentence, first person, concrete (places, resources, patterns, mistakes).
- ideas: up to 2 projects that would remove a recurring hardship or prepare for a foreseen shortage, chosen ONLY from the allowed blueprints, with a priority from 0 to 30 and a short reason. Return no ideas if nothing is clearly worth building.

Do not invent places or events that the memories do not mention. Answer only in the required JSON."""


def _clip(s, n=MAX_TEXT):
    return s[:n] if isinstance(s, str) else ''


def decision_schema(n_options, goal_keys):
    return {
        'type': 'object',
        'properties': {
            'choice': {'type': 'integer', 'enum': list(range(n_options))},
            'focus_goal': {'type': 'string', 'enum': [''] + sorted(set(goal_keys))},
            'thoughts': {'type': 'array', 'items': {'type': 'string'}},
            'reason': {'type': 'string'},
        },
        'required': ['choice', 'focus_goal', 'thoughts', 'reason'],
        'additionalProperties': False,
    }


def reflection_schema(blueprints):
    idea = {'type': 'object', 'properties': {
        'bp': {'type': 'string', 'enum': sorted(blueprints) or ['none']},
        'priority': {'type': 'number'}, 'why': {'type': 'string'}},
        'required': ['bp', 'priority', 'why'], 'additionalProperties': False}
    return {
        'type': 'object',
        'properties': {'dream': {'type': 'string'}, 'insights': {'type': 'array', 'items': {'type': 'string'}},
                       'ideas': {'type': 'array', 'items': idea}},
        'required': ['dream', 'insights', 'ideas'], 'additionalProperties': False,
    }


def _r(v, nd=0):
    try:
        return round(float(v), nd) if nd else int(round(float(v)))
    except (TypeError, ValueError):
        return v


def decision_prompt(o, candidates, examined, reflections):
    """User message: ECHO's situation plus the numbered options.

    `examined` maps candidate index -> {base, risk, notes, total} from the
    heuristic deliberation; `reflections` are ECHO's stored insights.
    """
    needs = {k: _r(v) for k, v in (o.get('needs') or {}).items()}
    ex = o.get('executive') if isinstance(o.get('executive'), dict) else {}
    lines = [f"Needs: {json.dumps(needs)}"]
    for key, label in (('inventory', 'Carrying'), ('tools', 'Tools'), ('stage', 'Stage of life'), ('project', 'Active project')):
        v = o.get(key)
        if v not in (None, '', [], {}):
            lines.append(f"{label}: {json.dumps(v) if not isinstance(v, str) else v}")
    clock = o.get('clock') if isinstance(o.get('clock'), dict) else {}
    if clock:
        lines.append(f"Time: day {clock.get('day')}, {'night' if clock.get('night') else 'day'}{', raining' if clock.get('raining') else ''}")
    fc = o.get('forecast') if isinstance(o.get('forecast'), dict) else {}
    for res in ('water', 'food'):
        if isinstance(fc.get(res), str):
            lines.append(f"Forecast {res}: {fc[res]}")
    goal = ex.get('goal') if isinstance(ex.get('goal'), dict) else {}
    if goal.get('label'):
        lines.append(f"Executive's current goal: {goal.get('label')} ({goal.get('level')}), because {goal.get('why')}")
    plan = ex.get('plan_text')
    if isinstance(plan, str) and plan:
        lines.append(f"Its plan: {plan}")
    goals = [g for g in ex.get('goals', []) if isinstance(g, dict)]
    if goals:
        lines.append('Goals on the table (key: label, level, priority): ' + '; '.join(
            f"{g.get('key')}: {g.get('label')}, {g.get('level')}, {_r(g.get('priority'))}" for g in goals[:6]))
    alerts = [a.get('text') for a in ex.get('alerts', []) if isinstance(a, dict) and a.get('text')]
    if alerts:
        lines.append('Recent warnings from the executive: ' + ' | '.join(_clip(a, 160) for a in alerts[:3]))
    mem = [m for m in o.get('memories', []) if isinstance(m, str)]
    if mem:
        lines.append('Recent memories (newest first):\n' + '\n'.join('- ' + _clip(m, 140) for m in mem[:12]))
    if reflections:
        lines.append('Lessons I have drawn before:\n' + '\n'.join('- ' + _clip(r, 160) for r in reflections[:6]))
    lines.append('Options:')
    for i, c in enumerate(candidates):
        e = examined.get(i, {})
        eff = c.get('effects') if isinstance(c.get('effects'), dict) else {}
        eff_txt = ', '.join(f"{k} {_r(v):+d}" for k, v in eff.items() if isinstance(v, (int, float)) and v)
        bits = [f"{i}. {_clip(c.get('label') or (str(c.get('action')) + ' ' + str(c.get('target'))), 90)}",
                f"~{_r(c.get('duration', 0))}s", f"{_r(c.get('distance', 0))} tiles"]
        if eff_txt:
            bits.append(f"effects: {eff_txt}")
        if c.get('goal'):
            bits.append(f"advances goal: {_clip(c['goal'], 60)}")
        if c.get('night'):
            bits.append('at night')
        if e:
            bits.append(f"score {_r(e.get('total', e.get('base', 0)))}")
            if e.get('notes'):
                bits.append('risk: ' + '; '.join(_clip(n, 90) for n in e['notes']))
        lines.append(' | '.join(bits))
    return '\n'.join(lines)


def reflection_prompt(r):
    lines = []
    for key, label in (('needs', 'Needs now'), ('inventory', 'Carrying'), ('tools', 'Tools'), ('built', 'Built so far'),
                       ('stage', 'Stage of life'), ('ideas', 'Ideas already held'), ('project', 'Active project'), ('forecast', 'Forecast')):
        v = r.get(key)
        if v not in (None, '', [], {}):
            lines.append(f"{label}: {json.dumps(v) if not isinstance(v, str) else v}")
    lines.append('Allowed blueprints: ' + ', '.join(r.get('blueprints', [])))
    mem = [m for m in r.get('memories', []) if isinstance(m, str)]
    lines.append('Recent experience (newest first):\n' + '\n'.join('- ' + _clip(m, 160) for m in mem[:30]))
    prior = [p for p in r.get('prior', []) if isinstance(p, str)]
    if prior:
        lines.append('Lessons already drawn (do not repeat them):\n' + '\n'.join('- ' + _clip(p, 160) for p in prior[:8]))
    return '\n'.join(lines)


def clean_decision(data, n_options, goal_keys):
    """Validates a model answer; raises LLMError if it is unusable."""
    if not isinstance(data, dict):
        raise LLMError('answer is not an object')
    choice = data.get('choice')
    if isinstance(choice, bool) or not isinstance(choice, int) or not 0 <= choice < n_options:
        raise LLMError(f'choice {choice!r} is not an offered option')
    focus = data.get('focus_goal')
    focus = focus if isinstance(focus, str) and focus in goal_keys else ''
    thoughts = [_clip(t) for t in data.get('thoughts', []) if isinstance(t, str) and t.strip()][:MAX_THOUGHTS]
    return {'choice': choice, 'focus': focus, 'thoughts': thoughts, 'reason': _clip(data.get('reason', ''))}


def clean_reflection(data, blueprints):
    if not isinstance(data, dict):
        raise LLMError('answer is not an object')
    ideas = []
    for i in data.get('ideas', []) if isinstance(data.get('ideas'), list) else []:
        if isinstance(i, dict) and i.get('bp') in blueprints and isinstance(i.get('why'), str):
            try:
                pr = max(0.0, min(30.0, float(i.get('priority', 10))))
            except (TypeError, ValueError):
                pr = 10.0
            ideas.append({'bp': i['bp'], 'priority': pr, 'why': _clip(i['why'], 120)})
    return {'dream': _clip(data.get('dream', ''), 300),
            'insights': [_clip(t) for t in data.get('insights', []) if isinstance(t, str) and t.strip()][:3],
            'ideas': ideas[:2]}


# --- providers ---------------------------------------------------------------

class Mind:
    provider = 'none'
    model = ''

    def complete_json(self, system, user, schema, purpose):
        raise NotImplementedError

    def decide(self, o, candidates, examined, reflections, goal_keys):
        t0 = time.perf_counter()
        data = self.complete_json(DECIDE_SYSTEM, decision_prompt(o, candidates, examined, reflections),
                                  decision_schema(len(candidates), goal_keys), 'decide')
        out = clean_decision(data, len(candidates), goal_keys)
        out['ms'] = int((time.perf_counter() - t0) * 1000)
        return out

    def reflect(self, r):
        t0 = time.perf_counter()
        bps = [b for b in r.get('blueprints', []) if isinstance(b, str)]
        out = clean_reflection(self.complete_json(REFLECT_SYSTEM, reflection_prompt(r), reflection_schema(bps), 'reflect'), bps)
        out['ms'] = int((time.perf_counter() - t0) * 1000)
        return out

    def describe(self):
        return {'provider': self.provider, 'model': self.model}


class ClaudeMind(Mind):
    """Claude via the official SDK, with structured outputs.

    Thinking is adaptive and always on for this model, and `effort` controls
    how much it thinks: decisions default to low effort (they happen often
    and the world waits), reflections to medium. Server-side refusal
    fallbacks are enabled so a declined request is retried on a fallback
    model instead of stalling ECHO.
    """
    provider = 'claude'

    def __init__(self, model=DEFAULT_CLAUDE_MODEL, decide_effort='low', reflect_effort='medium', timeout=60.0, client=None):
        if client is None:
            try:
                import anthropic
            except ImportError as e:
                raise LLMError('the anthropic package is not installed: py -3 -m pip install anthropic') from e
            client = anthropic.Anthropic(timeout=timeout, max_retries=1)
        self.client = client
        self.model = model
        self.effort = {'decide': decide_effort, 'reflect': reflect_effort}

    def complete_json(self, system, user, schema, purpose):
        try:
            import anthropic
            errors = (anthropic.APIStatusError, anthropic.APIConnectionError)
        except ImportError:
            errors = ()
        try:
            response = self.client.beta.messages.create(
                model=self.model,
                max_tokens=8000,
                betas=['server-side-fallback-2026-07-01'],
                fallbacks='default',
                system=[{'type': 'text', 'text': system, 'cache_control': {'type': 'ephemeral'}}],
                messages=[{'role': 'user', 'content': user}],
                output_config={'effort': self.effort.get(purpose, 'low'),
                               'format': {'type': 'json_schema', 'schema': schema}},
            )
        except errors as e:
            raise LLMError(f'Claude API error: {e}') from e
        if response.stop_reason == 'refusal':
            raise LLMError('Claude declined the request')
        if response.stop_reason == 'max_tokens':
            raise LLMError('Claude ran out of tokens before answering')
        text = next((b.text for b in response.content if b.type == 'text'), '')
        try:
            return json.loads(text)
        except json.JSONDecodeError as e:
            raise LLMError('Claude returned invalid JSON') from e


class OllamaMind(Mind):
    """A local model served by Ollama (https://ollama.com), stdlib HTTP only."""
    provider = 'ollama'

    def __init__(self, model=DEFAULT_OLLAMA_MODEL, url=DEFAULT_OLLAMA_URL, timeout=60.0):
        self.model = model
        self.url = url.rstrip('/')
        self.timeout = timeout

    def available(self):
        try:
            with urllib.request.urlopen(self.url + '/api/tags', timeout=2) as r:
                names = [m.get('name', '') for m in json.load(r).get('models', [])]
        except (OSError, ValueError):
            return False, 'Ollama is not running at ' + self.url
        if not any(n == self.model or n.split(':')[0] == self.model for n in names):
            return False, f'model {self.model} is not pulled (ollama pull {self.model})'
        return True, ''

    def complete_json(self, system, user, schema, purpose):
        body = json.dumps({'model': self.model, 'stream': False, 'format': schema, 'options': {'temperature': 0.3},
                           'messages': [{'role': 'system', 'content': system}, {'role': 'user', 'content': user}]}).encode()
        req = urllib.request.Request(self.url + '/api/chat', data=body, headers={'Content-Type': 'application/json'})
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                data = json.load(r)
        except (OSError, ValueError) as e:
            raise LLMError(f'Ollama error: {e}') from e
        try:
            return json.loads(data['message']['content'])
        except (KeyError, TypeError, json.JSONDecodeError) as e:
            raise LLMError('Ollama returned invalid JSON') from e


def has_claude_credentials():
    import os
    if os.environ.get('ANTHROPIC_API_KEY') or os.environ.get('ANTHROPIC_AUTH_TOKEN'):
        return True
    try:
        import subprocess
        out = subprocess.run(['ant', 'auth', 'status'], capture_output=True, text=True, timeout=5).stdout
        return '(active)' in out
    except (OSError, subprocess.SubprocessError):
        return False


def make_mind(kind='auto', model=None, ollama_url=DEFAULT_OLLAMA_URL, effort='low'):
    """Returns (mind or None, note). 'auto' prefers Claude when credentials and
    the SDK are present, then a running Ollama, else the heuristic formula."""
    notes = []
    if kind in ('auto', 'claude'):
        if kind == 'claude' or has_claude_credentials():
            try:
                return ClaudeMind(model or DEFAULT_CLAUDE_MODEL, decide_effort=effort), ''
            except LLMError as e:
                if kind == 'claude':
                    raise
                notes.append(str(e))
        else:
            notes.append('no Anthropic credentials (set ANTHROPIC_API_KEY or run `ant auth login`)')
    if kind in ('auto', 'ollama'):
        m = OllamaMind(model if kind == 'ollama' and model else DEFAULT_OLLAMA_MODEL, ollama_url)
        ok, why = m.available()
        if ok:
            return m, ''
        if kind == 'ollama':
            raise LLMError(why)
        notes.append(why)
    return None, '; '.join(notes)

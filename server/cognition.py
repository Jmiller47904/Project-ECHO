"""Cognition service for Project ECHO.

When a language model is configured (Claude or a local Ollama model, see
llm.py) it makes ECHO's decisions and reflects on its experience. The
deterministic deliberation below then acts as its advisor (scores and
foreseen risks shown to the model) and as the fallback whenever the model is
unavailable, slow, declines, or answers with anything that was not offered.
Without a model the service behaves exactly as before. The formula path needs
only the standard library; Claude needs `pip install anthropic`.
"""
import argparse
import json
import math
import sqlite3
import time
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCHEMA = '''
CREATE TABLE IF NOT EXISTS observations (agent TEXT, id TEXT, at REAL, payload TEXT, PRIMARY KEY(agent,id));
CREATE TABLE IF NOT EXISTS episodes (agent TEXT, id TEXT, at REAL, action TEXT, target TEXT, success INTEGER, payload TEXT, PRIMARY KEY(agent,id));
CREATE TABLE IF NOT EXISTS places (agent TEXT, id TEXT, kind TEXT, x INTEGER, y INTEGER, available INTEGER, last_seen REAL, PRIMARY KEY(agent,id));
CREATE TABLE IF NOT EXISTS decisions (agent TEXT, id TEXT, at REAL, payload TEXT, PRIMARY KEY(agent,id));
CREATE TABLE IF NOT EXISTS executive (agent TEXT, id TEXT, at REAL, decision TEXT, goal TEXT, payload TEXT, PRIMARY KEY(agent,id));
CREATE TABLE IF NOT EXISTS target_stats (agent TEXT, target TEXT, total REAL, n INTEGER, PRIMARY KEY(agent,target));
CREATE TABLE IF NOT EXISTS reflections (agent TEXT, id TEXT, at REAL, kind TEXT, text TEXT, source TEXT, PRIMARY KEY(agent,id));
CREATE INDEX IF NOT EXISTS episodes_agent ON episodes(agent);
'''
EXECUTIVE_KEEP = 2000   # executive snapshots kept per agent (oldest pruned)

GOALS = {'eat':'Satisfy hunger','drink':'Quench thirst','rest':'Recover energy','explore':'Explore unfamiliar territory','gather':'Stockpile materials','inspect':'Investigate something new','plan':'Plan a project','build':'Construct something','craft':'Craft a tool','tend':'Tend what I planted','store':'Store materials','fill':'Carry water'}
# ambition: the drive to make lasting progress. It rises slowly and only
# achievements (building, crafting, planting, tending) satisfy it.
NEED_KEYS = ('hunger', 'thirst', 'energy', 'curiosity', 'ambition')
NIGHT_REST_BONUS = 25.0   # sleepiness after dark
NIGHT_ROAM_FACTOR = 0.5   # exploring/inspecting in the dark is less attractive

# Deliberation constants. Mirrored by godot/scripts/cognition/deliberation.gd.
CRITICAL = 88.0       # hunger/thirst level the agent must never be caught away from relief at
SHORTLIST = 4         # options examined in depth
PLAN_BONUS = 22.0     # commitment to gathering what the active project still needs
FORESIGHT = 0.25      # weight of projected wellbeing gain
DETOUR = 1.25         # straight-line to route-length allowance when estimating a return trip
DEFAULT_RATES = {'hunger': 0.75, 'thirst': 1.05, 'energy': -0.35, 'curiosity': 0.5, 'ambition': 0.12}
SPEED_TILES = 150.0 / 64.0
MAX_GOAL_BONUS = 40.0  # cap on the executive's plan-step bonus (Godot executive.gd)
TRAIT_KEYS = ('curiosity','creativity','adaptability','persistence','risk_tolerance','resourcefulness','patience','planning','learning','self_preservation','industriousness')

def DRIVE(v):
    """Survival drives escalate past 55 so a distant necessity wins in time."""
    return v + max(0, v-55)*1.5

def urgencies(needs):
    """Drive strength per action. Mirrored by godot/scripts/cognition/local_policy.gd."""
    drive = DRIVE
    c, amb = needs['curiosity'], needs.get('ambition', 0)
    return {'eat': drive(needs['hunger']), 'drink': drive(needs['thirst']), 'rest': 100-needs['energy'],
            'explore': c*0.48+12, 'inspect': c*0.6+8,
            'gather': c*0.15+4,
            'plan': c*0.25+10+amb*0.3, 'build': c*0.1+28+amb*0.25, 'craft': c*0.1+26+amb*0.25,
            'tend': c*0.1+14+amb*0.3, 'store': c*0.1+20, 'fill': c*0.1+6}

def num(v, default=0.0, lo=-1e9, hi=1e9):
    try:
        f = float(v)
    except (TypeError, ValueError):
        return default
    return min(hi, max(lo, f)) if math.isfinite(f) else default

def affordance(c):
    """Optional quality multiplier the simulator attaches to a candidate (e.g. shelter rest)."""
    return num(c.get('affordance', 1.0), 1.0, 0.0, 3.0)

def goal_bonus(c):
    """Bonus the Godot executive gives to candidates that carry out its active plan."""
    return num(c.get('goal_bonus', 0), 0, 0, MAX_GOAL_BONUS)

def drive_of(c, needs, urgency):
    a = c['action']
    # "search" explores in order to satisfy an unmet need and borrows that need's drive.
    if a == 'search':
        n = c.get('need')
        return 0.8*DRIVE(needs[n]) + goal_bonus(c) if n in ('hunger','thirst') else -1000
    u = urgency.get(a, -1000)
    if u > -1000: u += goal_bonus(c)
    if a == 'plan':
        u += num(c.get('priority', 0), 0, 0, 30)
    if a == 'gather' and c.get('plan') is True:
        u += PLAN_BONUS + 0.15*needs.get('ambition', 0)
    if c.get('night') is True:
        if a == 'rest': u += NIGHT_REST_BONUS
        elif a in ('explore', 'inspect'): u *= NIGHT_ROAM_FACTOR
    return u

def admissible(c, needs, urgency):
    a = c['action']
    if a == 'search': return drive_of(c, needs, urgency) >= 30
    if a not in urgency: return False
    if a == 'eat': return needs['hunger'] >= 18
    if a == 'drink': return needs['thirst'] >= 18
    if a == 'plan': return needs['hunger'] < 60 and needs['thirst'] < 60 and needs['energy'] >= 30
    if a in ('build', 'craft', 'tend'): return needs['hunger'] < 75 and needs['thirst'] < 75
    return True

def reliability(c, history):
    """1.0 for untried targets; otherwise 25%..100% from the mean outcome."""
    h = history.get(c['target'])
    return 1.0 if h is None else 0.25 + 0.75*(h+1)/2

def duration(c):
    d = c.get('duration')
    return num(d, 0, 0, 3600) if d is not None else num(c['distance'], 0, 0, 1e4)/SPEED_TILES + 2.0

# Expected need change per action when the simulator does not say (matches Needs.satisfy).
DEFAULT_EFFECTS = {'eat': {'hunger': -45}, 'drink': {'thirst': -60}, 'rest': {'energy': 36},
                   'explore': {'curiosity': -18}, 'search': {'curiosity': -18}, 'inspect': {'curiosity': -12}, 'gather': {'curiosity': -4},
                   'plan': {'curiosity': -6, 'ambition': -6}, 'build': {'curiosity': -6, 'ambition': -8}, 'craft': {'curiosity': -6, 'ambition': -20},
                   'tend': {'ambition': -8}, 'fill': {}}

def effects(c):
    e = c.get('effects')
    if not isinstance(e, dict):
        e = DEFAULT_EFFECTS.get(c['action'], {})
    return {k: num(e.get(k, 0), 0, -100, 100) for k in NEED_KEYS}

def discomfort(p):
    return DRIVE(p['hunger']) + DRIVE(p['thirst']) + 0.6*(100-p['energy']) + 0.2*p['curiosity'] + 0.25*p['ambition']

def label(c):
    l = c.get('label')
    return l[:80] if isinstance(l, str) and l else f"{c['action']} {c['target']}"

def risk_scale(traits):
    """Risk tolerance (0..1) scales foreseen risk: 1.5 - rt, 1.0 when neutral or absent."""
    rt = num(traits.get('risk_tolerance', 0.5), 0.5, 0, 1) if isinstance(traits, dict) else 0.5
    return 1.5 - rt

def deliberate(needs, candidates, history, rates=None, traits=None, report=None):
    """Critical deliberation over the offered candidates.

    1. Score every admissible candidate (drive x affordance - distance + experience).
    2. Examine the best SHORTLIST in depth: project needs after travel and action
       (scaled by how reliable the target has been), estimate the risk of being
       caught far from water or food when the trip ends, and weigh project commitment.
    3. Pick the best examined option and explain it as a chain of thoughts.
    Risk is scaled by risk_scale(traits); a goal_bonus from the executive adds
    to urgency and is explained as a thought. Returns (chosen candidate,
    thoughts, reason). Mirrored by deliberation.gd.
    """
    rs = risk_scale(traits)
    needs = {k: num(needs.get(k, 0), 0, 0, 100) for k in NEED_KEYS}
    r = dict(DEFAULT_RATES)
    if isinstance(rates, dict):
        for k in NEED_KEYS:
            if k in rates: r[k] = num(rates[k], DEFAULT_RATES[k], -10, 10)
    urgency = urgencies(needs)
    def base(c):
        return drive_of(c, needs, urgency)*affordance(c) - 1.5*max(0, num(c['distance'])) + 9*history.get(c['target'], 0)
    valid = [c for c in candidates if admissible(c, needs, urgency)]
    if not valid:
        valid = candidates[:1] or [{'action':'rest','target':'self','distance':0}]
    ranked = sorted(enumerate(valid), key=lambda ic: (-base(ic[1]), ic[0]))
    shortlist = [c for _, c in ranked[:SHORTLIST]]
    sources = {'thirst': [c for c in candidates if c['action'] == 'drink'], 'hunger': [c for c in candidates if c['action'] == 'eat']}
    examined = []
    for c in shortlist:
        t = duration(c); rel = reliability(c, history); eff = effects(c)
        passive = {k: min(100, max(0, needs[k] + r[k]*t)) for k in NEED_KEYS}
        proj = {k: min(100, max(0, passive[k] + eff[k]*rel)) for k in NEED_KEYS}
        gain = discomfort(passive) - discomfort(proj)
        risk, risk_notes = 0.0, []
        for n in ('thirst', 'hunger'):
            if eff[n] < 0 or not sources[n]: continue
            back = min(math.hypot(num(c.get('x')) - num(s.get('x')), num(c.get('y')) - num(s.get('y'))) for s in sources[n])
            eta = proj[n] + r[n]*(back*DETOUR/SPEED_TILES + 2.4)
            if eta >= CRITICAL:
                risk += 40 + 2*(eta - CRITICAL)
                risk_notes.append(f"{n} would reach {min(eta, 100):.0f} before I could get back to {'water' if n == 'thirst' else 'food'}")
        if proj['energy'] < 10 and eff['energy'] <= 0:
            risk += 25; risk_notes.append('I would be exhausted by the end')
        risk *= rs
        total = base(c) + FORESIGHT*gain - risk
        examined.append({'c': c, 'base': base(c), 'gain': gain, 'risk': risk, 'notes': risk_notes, 'rel': rel, 'proj': proj, 't': t, 'total': total})
    if report is not None:
        # Advice for a language model: every admissible option's score, plus
        # foresight and risk for the shortlist. Keyed by candidate identity.
        for c in valid:
            report[id(c)] = {'base': base(c), 'total': base(c), 'notes': []}
        for e in examined:
            report[id(e['c'])] = {'base': e['base'], 'total': e['total'], 'risk': e['risk'], 'notes': e['notes']}
    best = examined[0]
    for e in examined[1:]:
        if e['total'] > best['total']: best = e
    chosen = best['c']
    thoughts = ['Weighed ' + '; '.join(f"{label(e['c'])} ({e['base']:.0f})" for e in examined)]
    for e in examined:
        if e is not best and e['notes']:
            thoughts.append(f"Ruled out {label(e['c'])}: " + ', '.join(e['notes']))
    for e in examined:
        if e['rel'] < 0.75:
            thoughts.append(f"Doubted {label(e['c'])}: it has let me down before (reliability {e['rel']*100:.0f}%)")
    p = best['proj']
    thoughts.append(f"Foresaw: after {label(chosen)} (~{best['t']:.0f}s) hunger {p['hunger']:.0f}, thirst {p['thirst']:.0f}, energy {p['energy']:.0f}")
    if best['notes']:
        thoughts.append('Accepted the risk: ' + ', '.join(best['notes']) + ' (no safer option)')
    if chosen.get('plan') is True or chosen['action'] in ('plan', 'build', 'craft', 'tend'):
        proj_name = chosen.get('project')
        thoughts.append('This serves my project' + (f": {proj_name}" if isinstance(proj_name, str) and proj_name else ''))
    if goal_bonus(chosen) > 0 and isinstance(chosen.get('goal'), str) and chosen['goal']:
        thoughts.append('This advances my goal: ' + chosen['goal'][:80])
    thoughts.append(f"Decided to {label(chosen)}")
    reason = (f"{chosen['action']} priority {drive_of(chosen, needs, urgency):.0f} x{affordance(chosen):.2g}; distance {chosen['distance']}; "
              f"experience adjustment {9*history.get(chosen['target'],0):+.1f}; foresight {FORESIGHT*best['gain']:+.1f}; risk -{best['risk']:.0f}; goal +{goal_bonus(chosen):.0f}")
    return chosen, [t[:200] for t in thoughts[:8]], reason

OBSERVATION_FIELDS = ('needs', 'position', 'inventory', 'goal', 'tools', 'project', 'clock', 'stage', 'decision_id', 'forecast')


class Brain:
    """SQLite-backed cognition. `mind` is an llm.Mind or None (formula only)."""

    def __init__(self, path, mind=None):
        self.path = path
        self.mind = mind
        self.llm_stats = {'decisions': 0, 'fallbacks': 0, 'reflections': 0, 'last_error': '', 'last_ms': 0}
        with closing(self.connect()) as db, db:
            db.executescript(SCHEMA)
            # Experience used to be re-aggregated from every episode on every
            # request (slow once the history is large). It is now kept as a
            # running sum, seeded once from the existing episodes.
            if db.execute('SELECT COUNT(*) FROM target_stats').fetchone()[0] == 0:
                db.execute("INSERT INTO target_stats SELECT agent, target, SUM(CASE WHEN success THEN 1.0 ELSE -1.0 END), COUNT(*) FROM episodes "
                           "WHERE COALESCE(json_extract(payload,'$.kind'),'outcome')='outcome' GROUP BY agent, target")

    def connect(self):
        db = sqlite3.connect(self.path, timeout=10)
        db.row_factory = sqlite3.Row
        db.execute('PRAGMA journal_mode=WAL')
        return db

    def _validate(self, o):
        agent, rid = o['agent'], o['request_id']
        needs, candidates = o['needs'], o['candidates']
        if not isinstance(agent, str) or not isinstance(rid, str) or not agent or not rid:
            raise ValueError('invalid identity')
        if not isinstance(needs, dict):
            raise ValueError('invalid needs')
        needs = {**needs}
        needs.setdefault('ambition', 0)   # v0.2 clients do not send ambition
        for k in NEED_KEYS:
            if isinstance(needs[k], bool) or not isinstance(needs[k], (int, float)) or not math.isfinite(needs[k]) or not 0 <= needs[k] <= 100:
                raise ValueError('invalid need')
        if not isinstance(candidates, list) or not all(isinstance(c, dict) and isinstance(c.get('action'), str) and isinstance(c.get('target'), str) for c in candidates):
            raise ValueError('invalid candidates')
        if len(candidates) > 400 or len(o.get('events', [])) > 1000:
            raise ValueError('too many records')
        traits = o.get('traits')
        if traits is not None:
            if not isinstance(traits, dict) or any(isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v) or not 0 <= v <= 1 for v in traits.values()):
                raise ValueError('invalid traits')
            traits = {k: float(traits[k]) for k in TRAIT_KEYS if k in traits}
        executive = o.get('executive')
        if executive is not None and not isinstance(executive, dict):
            raise ValueError('invalid executive')
        decision_id = o.get('decision_id')
        decision_id = decision_id[:64] if isinstance(decision_id, str) else ''
        return agent, rid, needs, candidates, traits, executive, decision_id

    def observe(self, o):
        agent, rid, needs, candidates, traits, executive, decision_id = self._validate(o)
        now = time.time()
        # Phase 1 (short transaction): store events, check idempotency, read experience.
        with closing(self.connect()) as db, db:
            db.execute('BEGIN IMMEDIATE')
            ack = []
            for e in o.get('events', []):
                cur = db.execute('INSERT OR IGNORE INTO episodes VALUES (?,?,?,?,?,?,?)', (agent, e['id'], now, e['action'], e['target'], int(e['success']), json.dumps(e)))
                ack.append(e['id'])
                if cur.rowcount and e.get('kind', 'outcome') == 'outcome':
                    db.execute('INSERT INTO target_stats VALUES (?,?,?,1) ON CONFLICT(agent,target) DO UPDATE SET total=total+excluded.total, n=n+1',
                               (agent, e['target'], 1.0 if e['success'] else -1.0))
            prior = db.execute('SELECT payload FROM decisions WHERE agent=? AND id=?', (agent, rid)).fetchone()
            if prior:
                return {**json.loads(prior['payload']), 'ack': ack}
            # Only the situation is kept per request, not the full candidate list
            # (that made the database grow by ~17 KB per decision).
            db.execute('INSERT INTO observations VALUES (?,?,?,?)', (agent, rid, now, json.dumps({k: o[k] for k in OBSERVATION_FIELDS if k in o})))
            for p in o.get('visible', []):
                db.execute('INSERT OR REPLACE INTO places VALUES (?,?,?,?,?,?,?)', (agent, p['id'], p['kind'], p['x'], p['y'], int(p['available']), now))
            # Outcome history is individual to the agent. It adjusts target preferences,
            # but can never create an action that the simulator did not offer.
            history = {r['target']: r['total'] / r['n'] for r in db.execute('SELECT target, total, n FROM target_stats WHERE agent=? AND n > 0', (agent,))}
            lessons = [r['text'] for r in db.execute('SELECT text FROM reflections WHERE agent=? AND kind=? ORDER BY at DESC LIMIT 6', (agent, 'insight'))]
        # Phase 2 (no lock held): deliberate, and let the language model decide.
        report = {}
        chosen, thoughts, reason = deliberate(needs, candidates, history, o.get('rates'), traits, report)
        mode, llm_info, focus = 'formula', None, ''
        if self.mind is not None and candidates:
            goal_keys = [g.get('key') for g in (executive or {}).get('goals', []) if isinstance(g, dict) and isinstance(g.get('key'), str)]
            examined = {i: report[id(c)] for i, c in enumerate(candidates) if id(c) in report}
            try:
                d = self.mind.decide(o, candidates, examined, lessons, goal_keys)
                advised = chosen
                chosen = candidates[d['choice']]
                thoughts = d['thoughts'] + ([f"(The formula would have chosen to {label(advised)})"] if advised is not chosen else [])
                thoughts.append(f"Decided to {label(chosen)}")
                reason = f"{self.mind.provider}: {d['reason']}" if d['reason'] else f"{self.mind.provider} decision"
                mode, focus = 'llm', d['focus']
                llm_info = {**self.mind.describe(), 'ms': d['ms']}
                self.llm_stats['decisions'] += 1
                self.llm_stats['last_ms'] = d['ms']
            except Exception as e:   # any model failure falls back to the formula
                self.llm_stats['fallbacks'] += 1
                self.llm_stats['last_error'] = str(e)[:200]
                reason += f" (language model unavailable: {str(e)[:80]})"
                mode = 'fallback'
        goal = GOALS.get(chosen['action'], 'Orient') if chosen['action'] != 'search' else 'Search for ' + ('water' if chosen.get('need') == 'thirst' else 'food')
        result = {'request_id': rid, 'decision_id': decision_id, 'action': chosen['action'], 'target': chosen['target'], 'goal': goal,
                  'reason': reason[:300], 'thoughts': [t[:200] for t in thoughts[:8]], 'expires_in': 5, 'mode': mode, 'focus': focus,
                  'llm': llm_info}
        # Phase 3: record the decision and the executive's state.
        with closing(self.connect()) as db, db:
            db.execute('INSERT OR IGNORE INTO decisions VALUES (?,?,?,?)', (agent, rid, now, json.dumps(result)))
            if executive is not None:
                # Strategic state (goal hierarchy, plan, forecast, loop alerts) is
                # Godot's; Python keeps a bounded history of it for analysis.
                g = executive.get('goal')
                gl = g.get('label', '') if isinstance(g, dict) and isinstance(g.get('label', ''), str) else ''
                db.execute('INSERT OR REPLACE INTO executive VALUES (?,?,?,?,?,?)', (agent, rid, now, decision_id, gl[:120], json.dumps({**executive, 'traits': traits or {}})))
                db.execute('DELETE FROM executive WHERE agent=? AND rowid NOT IN (SELECT rowid FROM executive WHERE agent=? ORDER BY at DESC, rowid DESC LIMIT ?)', (agent, agent, EXECUTIVE_KEEP))
        return {**result, 'ack': ack}

    def reflect(self, r):
        """Dream-time consolidation by the language model. Ideas are only
        suggestions: Godot accepts those naming a blueprint it knows."""
        agent, rid = r.get('agent'), r.get('request_id')
        if not isinstance(agent, str) or not isinstance(rid, str) or not agent or not rid:
            raise ValueError('invalid identity')
        if not isinstance(r.get('memories', []), list) or not isinstance(r.get('blueprints', []), list):
            raise ValueError('invalid reflection request')
        if self.mind is None:
            return {'request_id': rid, 'mode': 'none', 'dream': '', 'insights': [], 'ideas': []}
        with closing(self.connect()) as db:
            prior = [x['text'] for x in db.execute('SELECT text FROM reflections WHERE agent=? AND kind=? ORDER BY at DESC LIMIT 8', (agent, 'insight'))]
        try:
            out = self.mind.reflect({**r, 'prior': prior})
        except Exception as e:
            self.llm_stats['last_error'] = str(e)[:200]
            return {'request_id': rid, 'mode': 'fallback', 'error': str(e)[:200], 'dream': '', 'insights': [], 'ideas': []}
        self.llm_stats['reflections'] += 1
        now = time.time()
        with closing(self.connect()) as db, db:
            for i, (kind, text) in enumerate([('dream', out['dream'])] + [('insight', t) for t in out['insights']]):
                if text:
                    db.execute('INSERT OR REPLACE INTO reflections VALUES (?,?,?,?,?,?)', (agent, f'{rid}-{i}', now, kind, text, self.mind.provider))
        return {'request_id': rid, 'mode': 'llm', **out, 'llm': self.mind.describe()}

    def status(self):
        return {'status': 'ok', 'mode': 'llm' if self.mind else 'formula', 'llm': self.mind.describe() if self.mind else None, 'stats': dict(self.llm_stats)}

    def memory(self, agent):
        with closing(self.connect()) as db:
            episodes = []
            for r in db.execute("SELECT id,action,target,success,at,json_extract(payload,'$.kind') kind,json_extract(payload,'$.note') note FROM episodes WHERE agent=? ORDER BY rowid DESC LIMIT 30", (agent,)):
                e = dict(r); e['kind'] = e['kind'] or 'outcome'; episodes.append(e)
            counts = {t: db.execute(f'SELECT COUNT(*) FROM {t} WHERE agent=?', (agent,)).fetchone()[0] for t in ('episodes', 'places', 'decisions', 'observations', 'executive', 'reflections')}
            last = db.execute('SELECT payload FROM executive WHERE agent=? ORDER BY at DESC, rowid DESC LIMIT 1', (agent,)).fetchone()
            goals = [dict(r) for r in db.execute('SELECT goal, COUNT(*) n FROM executive WHERE agent=? AND goal <> ? GROUP BY goal ORDER BY n DESC LIMIT 8', (agent, ''))]
            refl = [dict(r) for r in db.execute('SELECT at, kind, text, source FROM reflections WHERE agent=? ORDER BY at DESC LIMIT 10', (agent,))]
            return {'agent': agent, 'places': [dict(r) for r in db.execute('SELECT id,kind,x,y,available,last_seen FROM places WHERE agent=? ORDER BY id', (agent,))], 'episodes': episodes, 'counts': counts,
                    'executive': json.loads(last['payload']) if last else None, 'goal_history': goals, 'reflections': refl, **self.status()}


def handler_for(brain):
    from urllib.parse import urlparse, parse_qs
    class Handler(BaseHTTPRequestHandler):
        def reply(self, status, data):
            body = json.dumps(data).encode(); self.send_response(status); self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
        def do_GET(self):
            u = urlparse(self.path)
            if u.path == '/health': self.reply(200, brain.status())
            elif u.path == '/memory': self.reply(200, brain.memory(parse_qs(u.query).get('agent', ['echo-01'])[0]))
            else: self.reply(404, {'error': 'not found'})
        def do_POST(self):
            routes = {'/observe': brain.observe, '/reflect': brain.reflect}
            if self.path not in routes: return self.reply(404, {'error': 'not found'})
            try:
                n = int(self.headers.get('Content-Length', '0'))
                if not 0 < n <= 262144: raise ValueError('invalid request size')
                self.reply(200, routes[self.path](json.loads(self.rfile.read(n))))
            except (KeyError, TypeError, ValueError, OverflowError) as e: self.reply(400, {'error': str(e)})
        def log_message(self, fmt, *args):
            if not self.path.startswith(('/observe', '/memory', '/health')):
                super().log_message(fmt, *args)
    return Handler


def main():
    p = argparse.ArgumentParser(description='ECHO cognition service')
    p.add_argument('--db', default=str(Path(__file__).with_name('echo.sqlite3')))
    p.add_argument('--port', type=int, default=8765)
    p.add_argument('--llm', choices=('auto', 'claude', 'ollama', 'none'), default='auto',
                   help='who decides: auto = Claude if credentials exist, else a running Ollama, else the formula')
    p.add_argument('--model', default=None, help='model id (default claude-opus-5-5, or llama3.1:8b for Ollama)')
    p.add_argument('--ollama-url', default='http://127.0.0.1:11434')
    p.add_argument('--effort', choices=('low', 'medium', 'high', 'xhigh', 'max'), default='low', help='Claude thinking effort for decisions')
    args = p.parse_args()
    import llm
    mind, note = (None, 'disabled with --llm none') if args.llm == 'none' else llm.make_mind(args.llm, args.model, args.ollama_url, args.effort)
    server = ThreadingHTTPServer(('127.0.0.1', args.port), handler_for(Brain(args.db, mind)))
    who = f"{mind.provider} ({mind.model})" if mind else f"the deliberation formula ({note})"
    print(f'ECHO cognition listening on http://127.0.0.1:{args.port}; decisions by {who}', flush=True)
    try: server.serve_forever()
    except KeyboardInterrupt: pass
    finally: server.server_close()

if __name__ == '__main__': main()

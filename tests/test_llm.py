"""Language-model decision making: tested with stub minds and fake clients,
so no network access, credentials or cost are involved."""
import json
import sqlite3
from contextlib import closing
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'server'))
import llm
from cognition import Brain


class StubMind(llm.Mind):
    provider, model = 'stub', 'stub-1'

    def __init__(self, answer=None, error=None, reflection=None):
        self.answer, self.error, self.reflection = answer, error, reflection
        self.calls = []

    def complete_json(self, system, user, schema, purpose):
        self.calls.append({'system': system, 'user': user, 'schema': schema, 'purpose': purpose})
        if self.error:
            raise self.error
        return self.answer if purpose == 'decide' else self.reflection


def obs(**kw):
    o = dict(agent='echo-01', request_id='r1', needs=dict(hunger=30, thirst=30, energy=80, curiosity=40, ambition=10, health=100),
             candidates=[dict(action='explore', target='9,9', distance=3, label='explore toward 9,9'),
                         dict(action='drink', target='pond', distance=8, x=8, y=8, label='drink at the pond'),
                         dict(action='rest', target='self', distance=0, label='rest here')],
             visible=[], events=[], memories=['Drank from a pond', 'Discovered a berry bush'],
             executive={'goal': {'key': 'expand', 'label': 'Expand known territory', 'level': 'long', 'why': 'much is unknown'},
                        'goals': [{'key': 'expand', 'label': 'Expand known territory', 'level': 'long', 'priority': 25},
                                  {'key': 'water_reliable', 'label': 'Establish reliable access to water', 'level': 'medium', 'priority': 40}],
                        'plan_text': 'explore unfamiliar land', 'alerts': []})
    o.update(kw)
    return o


class LLMDecisionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.db = Path(self.tmp.name) / 'llm.db'
    def tearDown(self): self.tmp.cleanup()

    def test_model_decides_among_offered_options(self):
        mind = StubMind({'choice': 1, 'focus_goal': 'water_reliable', 'thoughts': ['The pond is my safest bet.'], 'reason': 'Water first.'})
        r = Brain(self.db, mind).observe(obs())
        self.assertEqual((r['action'], r['target'], r['mode'], r['focus']), ('drink', 'pond', 'llm', 'water_reliable'))
        self.assertEqual(r['thoughts'][0], 'The pond is my safest bet.')
        self.assertTrue(r['thoughts'][-1].startswith('Decided to drink'))
        self.assertEqual(r['llm']['provider'], 'stub')
        self.assertTrue(any('formula would have chosen' in t for t in r['thoughts']))   # the formula preferred exploring

    def test_the_model_sees_situation_options_and_advice(self):
        mind = StubMind({'choice': 0, 'focus_goal': '', 'thoughts': [], 'reason': ''})
        Brain(self.db, mind).observe(obs())
        call = mind.calls[0]
        self.assertIn('0. explore toward 9,9', call['user']); self.assertIn('2. rest here', call['user'])
        self.assertIn('score', call['user']); self.assertIn('Drank from a pond', call['user'])
        self.assertIn('Establish reliable access to water', call['user'])
        self.assertEqual(call['schema']['properties']['choice']['enum'], [0, 1, 2])
        self.assertEqual(call['schema']['properties']['focus_goal']['enum'], ['', 'expand', 'water_reliable'])
        self.assertIn('ONLY one of the numbered options', call['system'])

    def test_invalid_or_failed_answers_fall_back_to_the_formula(self):
        formula = Brain(self.db).observe(obs(request_id='f0'))
        for i, mind in enumerate([StubMind({'choice': 7, 'focus_goal': '', 'thoughts': [], 'reason': ''}),
                                  StubMind({'choice': True, 'focus_goal': '', 'thoughts': [], 'reason': ''}),
                                  StubMind(['not', 'an', 'object']),
                                  StubMind(error=llm.LLMError('offline')),
                                  StubMind(error=RuntimeError('unexpected'))]):
            b = Brain(self.db, mind)
            r = b.observe(obs(request_id=f'f{i + 1}'))
            self.assertEqual((r['action'], r['target'], r['mode']), (formula['action'], formula['target'], 'fallback'), i)
            self.assertIn('language model unavailable', r['reason'])
            self.assertEqual(b.status()['stats']['fallbacks'], 1)

    def test_unknown_focus_is_ignored_and_thoughts_bounded(self):
        mind = StubMind({'choice': 2, 'focus_goal': 'conquer_world', 'thoughts': ['x' * 900] * 9, 'reason': 'r' * 900})
        r = Brain(self.db, mind).observe(obs())
        self.assertEqual(r['focus'], '')
        self.assertLessEqual(len(r['thoughts']), 8); self.assertTrue(all(len(t) <= 200 for t in r['thoughts']))
        self.assertLessEqual(len(r['reason']), 300)

    def test_reflection_is_stored_and_informs_later_decisions(self):
        mind = StubMind({'choice': 0, 'focus_goal': '', 'thoughts': [], 'reason': ''},
                        reflection={'dream': 'I dreamt of a dry pond.', 'insights': ['The spawn pond runs low by evening.'],
                                    'ideas': [{'bp': 'rain_barrel', 'priority': 99, 'why': 'water near home'}, {'bp': 'castle', 'priority': 5, 'why': 'x'}]})
        b = Brain(self.db, mind)
        out = b.reflect({'agent': 'echo-01', 'request_id': 'd1', 'memories': ['Drank from a pond; the water is getting low'], 'blueprints': ['rain_barrel', 'canteen']})
        self.assertEqual(out['mode'], 'llm'); self.assertEqual(out['ideas'], [{'bp': 'rain_barrel', 'priority': 30.0, 'why': 'water near home'}])
        b.observe(obs(request_id='after'))
        self.assertIn('The spawn pond runs low by evening.', mind.calls[-1]['user'])
        m = b.memory('echo-01'); self.assertEqual(m['counts']['reflections'], 2); self.assertEqual(m['mode'], 'llm')
        self.assertEqual(Brain(self.db).reflect({'agent': 'echo-01', 'request_id': 'd2', 'memories': [], 'blueprints': []})['mode'], 'none')
        with self.assertRaises(ValueError): b.reflect({'agent': '', 'request_id': 'x'})

    def test_formula_mode_is_unchanged_without_a_model(self):
        r = Brain(self.db).observe(obs()); self.assertEqual(r['mode'], 'formula'); self.assertIsNone(r['llm'])
        self.assertEqual(Brain(self.db).status()['mode'], 'formula')


class StorageTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(); self.db = Path(self.tmp.name) / 's.db'
    def tearDown(self): self.tmp.cleanup()

    def test_experience_is_kept_incrementally_and_matches_full_aggregation(self):
        b = Brain(self.db)
        ev = [dict(id=f'e{i}', action='eat', target='a' if i % 3 else 'b', success=i % 2 == 0, kind='outcome') for i in range(9)]
        ev += [dict(id='m1', action='discover', target='a', success=True, kind='memory')]
        b.observe(obs(events=ev, request_id='x1')); b.observe(obs(events=ev, request_id='x2'))   # resent events count once
        with closing(sqlite3.connect(self.db)) as db, db:
            inc = {t: s / n for t, s, n in db.execute('SELECT target,total,n FROM target_stats')}
            full = {t: q for t, q in db.execute("SELECT target, AVG(CASE WHEN success THEN 1.0 ELSE -1.0 END) FROM episodes WHERE COALESCE(json_extract(payload,'$.kind'),'outcome')='outcome' GROUP BY target")}
        self.assertEqual(inc.keys(), full.keys())
        for k in inc: self.assertAlmostEqual(inc[k], full[k])

    def test_existing_history_is_seeded_once(self):
        Brain(self.db).observe(obs(events=[dict(id='e1', action='eat', target='a', success=False)]))
        with closing(sqlite3.connect(self.db)) as db, db: db.execute('DELETE FROM target_stats')
        Brain(self.db)
        with closing(sqlite3.connect(self.db)) as db, db: self.assertEqual(db.execute('SELECT total, n FROM target_stats').fetchall(), [(-1.0, 1)])

    def test_observations_no_longer_store_candidates(self):
        Brain(self.db).observe(obs())
        with closing(sqlite3.connect(self.db)) as db, db: p = json.loads(db.execute('SELECT payload FROM observations').fetchone()[0])
        self.assertNotIn('candidates', p); self.assertIn('needs', p)


class FakeBeta:
    def __init__(self, response): self.response, self.kwargs = response, None
    def create(self, **kw): self.kwargs = kw; return self.response


class ProviderTests(unittest.TestCase):
    def claude(self, text, stop='end_turn'):
        resp = SimpleNamespace(stop_reason=stop, content=[SimpleNamespace(type='thinking', thinking=''), SimpleNamespace(type='text', text=text)])
        fake = FakeBeta(resp)
        return llm.ClaudeMind(client=SimpleNamespace(beta=SimpleNamespace(messages=fake))), fake

    def test_claude_request_shape(self):
        mind, fake = self.claude(json.dumps({'choice': 1, 'focus_goal': '', 'thoughts': ['ok'], 'reason': 'r'}))
        d = mind.decide(obs(), obs()['candidates'], {}, [], ['expand'])
        self.assertEqual(d['choice'], 1)
        kw = fake.kwargs
        self.assertEqual(kw['model'], 'claude-opus-5-5'); self.assertEqual(kw['fallbacks'], 'default')
        self.assertIn('server-side-fallback-2026-07-01', kw['betas'])
        self.assertEqual(kw['output_config']['effort'], 'low'); self.assertEqual(kw['output_config']['format']['type'], 'json_schema')
        self.assertEqual(kw['system'][0]['cache_control'], {'type': 'ephemeral'})
        self.assertNotIn('thinking', kw); self.assertNotIn('temperature', kw)

    def test_claude_refusal_and_bad_json_raise(self):
        for text, stop in (('{}', 'refusal'), ('not json', 'end_turn'), ('{"choice": 1}', 'max_tokens')):
            mind, _ = self.claude(text, stop)
            with self.assertRaises(llm.LLMError): mind.decide(obs(), obs()['candidates'], {}, [], [])

    def test_ollama_round_trip(self):
        seen = {}
        class H(BaseHTTPRequestHandler):
            def do_GET(self):
                b = json.dumps({'models': [{'name': 'llama3.1:8b'}]}).encode(); self.send_response(200); self.end_headers(); self.wfile.write(b)
            def do_POST(self):
                seen['body'] = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                b = json.dumps({'message': {'content': json.dumps({'choice': 2, 'focus_goal': '', 'thoughts': [], 'reason': 'rest'})}}).encode()
                self.send_response(200); self.end_headers(); self.wfile.write(b)
            def log_message(self, *a): pass
        s = ThreadingHTTPServer(('127.0.0.1', 0), H); t = threading.Thread(target=s.serve_forever, daemon=True); t.start()
        try:
            m = llm.OllamaMind(url=f'http://127.0.0.1:{s.server_port}')
            self.assertEqual(m.available(), (True, ''))
            self.assertEqual(m.decide(obs(), obs()['candidates'], {}, [], [])['choice'], 2)
            self.assertEqual(seen['body']['format']['properties']['choice']['enum'], [0, 1, 2]); self.assertFalse(seen['body']['stream'])
            self.assertFalse(llm.OllamaMind(model='mistral', url=f'http://127.0.0.1:{s.server_port}').available()[0])
        finally:
            s.shutdown(); s.server_close()
        self.assertFalse(llm.OllamaMind(url='http://127.0.0.1:9').available()[0])

    def test_auto_selection_falls_back_to_formula(self):
        mind, note = llm.make_mind('ollama' if False else 'auto', ollama_url='http://127.0.0.1:9') if not llm.has_claude_credentials() else (None, 'skip')
        if note != 'skip':
            self.assertIsNone(mind); self.assertIn('Ollama is not running', note)


if __name__ == '__main__':
    unittest.main()

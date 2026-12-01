import sys, tempfile, unittest, json, threading
from pathlib import Path
from urllib.request import urlopen, Request
from http.server import ThreadingHTTPServer
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'server'))
from cognition import Brain, handler_for, deliberate

class CognitionTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.db=Path(self.tmp.name)/'test.db'; self.brain=Brain(self.db)
    def tearDown(self): self.tmp.cleanup()
    def obs(self, **kw):
        return dict(agent='echo-01', request_id='r1', needs=dict(hunger=20,thirst=90,energy=80,curiosity=40), candidates=[dict(action='drink',target='pond',distance=2),dict(action='eat',target='berry',distance=1),dict(action='rest',target='self',distance=0)], visible=[dict(id='pond',kind='water',x=2,y=3,available=True)], events=[], **kw) if not kw else {**self.obs(),**kw}
    def test_thirst_priority(self): self.assertEqual(self.brain.observe(self.obs())['action'],'drink')
    def test_persistence_and_idempotency(self):
        e=dict(id='event-1',action='drink',target='pond',success=True)
        a=self.brain.observe(self.obs(events=[e])); b=Brain(self.db); self.assertEqual(a,b.observe(self.obs(events=[e])))
        self.assertEqual(len(b.memory('echo-01')['episodes']),1); self.assertEqual(b.memory('echo-01')['places'][0]['id'],'pond')
    def test_agent_isolation(self):
        self.brain.observe(self.obs()); self.assertEqual(self.brain.memory('echo-02')['places'],[])
    def test_experience_changes_choice(self):
        o=self.obs(needs=dict(hunger=80,thirst=80,energy=95,curiosity=10),candidates=[dict(action='eat',target='a',distance=1),dict(action='eat',target='b',distance=2)])
        self.assertEqual(self.brain.observe(o)['target'],'a')
        o.update(request_id='r2',events=[dict(id='e',action='eat',target='a',success=False),dict(id='f',action='eat',target='b',success=True)])
        self.assertEqual(self.brain.observe(o)['target'],'b')
    def test_http_round_trip(self):
        s=ThreadingHTTPServer(('127.0.0.1',0),handler_for(self.brain)); t=threading.Thread(target=s.serve_forever,daemon=True); t.start()
        try:
            base=f'http://127.0.0.1:{s.server_port}'
            with urlopen(base+'/health') as r: self.assertEqual(json.load(r)['status'],'ok')
            req=Request(base+'/observe',data=json.dumps(self.obs()).encode(),headers={'Content-Type':'application/json'})
            with urlopen(req) as r: self.assertEqual(json.load(r)['action'],'drink')
            with urlopen(base+'/memory?agent=echo-01') as r: self.assertEqual(len(json.load(r)['places']),1)
        finally: s.shutdown(); s.server_close(); t.join()
    def test_memories_do_not_bias_preference(self):
        # Many successful "discover" memories for target a must not outweigh one failed eat.
        o=self.obs(needs=dict(hunger=80,thirst=10,energy=95,curiosity=10),candidates=[dict(action='eat',target='a',distance=1),dict(action='eat',target='b',distance=2)],
                   events=[dict(id=f'm{i}',kind='memory',action='discover',target='a',success=True,note='Discovered a berry bush') for i in range(5)]+[dict(id='x',kind='outcome',action='eat',target='a',success=False)])
        self.assertEqual(self.brain.observe(o)['target'],'b')
    def test_affordance_prefers_shelter(self):
        o=self.obs(needs=dict(hunger=0,thirst=0,energy=30,curiosity=0),candidates=[dict(action='rest',target='self',distance=0,affordance=1.0),dict(action='rest',target='shelter',distance=6,affordance=1.6)])
        r=self.brain.observe(o); self.assertEqual(r['target'],'shelter'); self.assertEqual(r['goal'],'Recover energy')
    def test_bad_affordance_is_neutralised(self):
        o=self.obs(needs=dict(hunger=0,thirst=0,energy=30,curiosity=0),candidates=[dict(action='rest',target='self',distance=0),dict(action='rest',target='evil',distance=0,affordance=float('inf'))])
        self.assertIn(self.brain.observe(o)['target'],('self','evil'))
        o2=self.obs(request_id='r9',candidates=[dict(action='rest',target='self',distance=0,affordance='nope')])
        self.assertEqual(self.brain.observe(o2)['target'],'self')
    def test_inspect_and_gather_actions(self):
        o=self.obs(needs=dict(hunger=0,thirst=0,energy=100,curiosity=90),candidates=[dict(action='inspect',target='new-rock',distance=3),dict(action='gather',target='tree',distance=1),dict(action='rest',target='self',distance=0)])
        self.assertEqual(self.brain.observe(o)['action'],'inspect')
    def test_memory_counts_and_notes(self):
        self.brain.observe(self.obs(events=[dict(id='m1',kind='memory',action='discover',target='pond',success=True,note='Located a water source'),dict(id='o1',action='drink',target='pond',success=True)]))
        m=self.brain.memory('echo-01'); self.assertEqual(m['counts']['episodes'],2); self.assertEqual(m['counts']['decisions'],1)
        kinds={e['id']:(e['kind'],e['note']) for e in m['episodes']}
        self.assertEqual(kinds['m1'],('memory','Located a water source')); self.assertEqual(kinds['o1'][0],'outcome')
    def test_critical_thirst_beats_nearby_curiosity(self):
        o=self.obs(needs=dict(hunger=10,thirst=80,energy=90,curiosity=90),candidates=[dict(action='drink',target='far-pond',distance=30),dict(action='inspect',target='rock',distance=1),dict(action='explore',target='3,4',distance=4)])
        self.assertEqual(self.brain.observe(o)['action'],'drink')
    def test_search_driven_by_unmet_need(self):
        # Thirsty, no water offered, little curiosity: searching beats resting in the shelter.
        o=self.obs(needs=dict(hunger=10,thirst=85,energy=55,curiosity=5),candidates=[dict(action='rest',target='shelter',distance=10,affordance=1.6),dict(action='explore',target='4,4',distance=8),dict(action='search',target='4,4',distance=8,need='thirst')])
        r=self.brain.observe(o); self.assertEqual(r['action'],'search'); self.assertEqual(r['goal'],'Search for water')
        o2=self.obs(request_id='r2',needs=dict(hunger=10,thirst=20,energy=55,curiosity=5),candidates=[dict(action='rest',target='self',distance=0),dict(action='search',target='4,4',distance=2,need='thirst')])
        self.assertEqual(self.brain.observe(o2)['action'],'rest')
    def test_shared_deliberation_cases(self):
        # The same fixture is checked by the Godot scenario suite against deliberation.gd.
        cases = json.loads((Path(__file__).with_name('deliberation_cases.json')).read_text(encoding='utf-8'))['cases']
        for c in cases:
            with self.subTest(c['name']):
                chosen, thoughts, _ = deliberate(c['needs'], c['candidates'], c['history'])
                self.assertEqual(chosen['target'], c['expect'])
                self.assertTrue(any(t.startswith(c['expect_thought']) for t in thoughts), thoughts)
    def test_response_carries_bounded_thoughts(self):
        r = self.brain.observe(self.obs())
        self.assertTrue(r['thoughts'] and all(isinstance(t, str) and len(t) <= 200 for t in r['thoughts']) and len(r['thoughts']) <= 8)
        self.assertTrue(r['thoughts'][-1].startswith('Decided to'))
        self.assertIn('foresight', r['reason'])
    def test_hostile_candidate_fields_are_neutralised(self):
        o = self.obs(needs=dict(hunger=10,thirst=10,energy=30,curiosity=10), candidates=[
            dict(action='rest',target='self',distance=0,duration='soon',effects='lots',label=7),
            dict(action='rest',target='x',distance=0,duration=float('nan'),effects={'energy':float('inf')},priority=1e9)])
        r = self.brain.observe(o); self.assertIn(r['target'], ('self','x'))
        with self.assertRaises(ValueError): self.brain.observe(self.obs(request_id='bad', candidates=[dict(action=1,target='self',distance=0)]))
    def test_projects_wait_for_survival(self):
        cands = [dict(action='plan',target='idea:campfire',distance=0,priority=30), dict(action='rest',target='self',distance=0)]
        self.assertEqual(self.brain.observe(self.obs(needs=dict(hunger=70,thirst=20,energy=80,curiosity=90), candidates=cands))['action'], 'rest')
        self.assertEqual(self.brain.observe(self.obs(request_id='r2', needs=dict(hunger=20,thirst=20,energy=80,curiosity=60), candidates=cands))['action'], 'plan')
    def test_ambition_is_optional_but_validated(self):
        # v0.2 clients send no ambition; it defaults to 0. A bad value is rejected.
        self.assertEqual(self.brain.observe(self.obs())['action'], 'drink')
        with self.assertRaises(ValueError):
            self.brain.observe(self.obs(request_id='a1', needs=dict(hunger=10,thirst=10,energy=50,curiosity=10,ambition=150)))
        with self.assertRaises(ValueError):
            self.brain.observe(self.obs(request_id='a2', needs=dict(hunger=10,thirst=10,energy=50,curiosity=10,ambition=True)))
    def test_goal_bonus_guides_but_is_bounded(self):
        # The executive's bonus can tip a close choice, but is capped and cannot beat a critical drive.
        base = dict(needs=dict(hunger=30,thirst=30,energy=80,curiosity=40), candidates=[dict(action='explore',target='9,9',distance=3),dict(action='fill',target='pond',distance=4)])
        self.assertEqual(self.brain.observe(self.obs(request_id='g0', **base))['action'], 'explore')
        base['candidates'][1]['goal_bonus'] = 26
        self.assertEqual(self.brain.observe(self.obs(request_id='g1', **base))['action'], 'fill')
        thirsty = dict(needs=dict(hunger=10,thirst=92,energy=80,curiosity=10), candidates=[dict(action='drink',target='pond',distance=6),dict(action='gather',target='tree',distance=1,goal_bonus=1e9)])
        self.assertEqual(self.brain.observe(self.obs(request_id='g2', **thirsty))['action'], 'drink')
    def test_risk_tolerance_scales_risk(self):
        from cognition import risk_scale
        self.assertAlmostEqual(risk_scale(None), 1.0); self.assertAlmostEqual(risk_scale({'risk_tolerance': 0.5}), 1.0)
        self.assertLess(risk_scale({'risk_tolerance': 0.9}), risk_scale({'risk_tolerance': 0.1}))
        self.assertAlmostEqual(risk_scale({'risk_tolerance': 'x'}), 1.0)
        # A long survey that may leave thirst critical far from water: a cautious mind refuses it, a bold one takes it.
        needs = dict(hunger=20, thirst=40, energy=80, curiosity=100)
        cands = [dict(action='explore',target='40,0',distance=4,x=40,y=0,duration=25,effects=dict(curiosity=-18)), dict(action='drink',target='pond',distance=20,x=0,y=0,duration=11,effects=dict(thirst=-60))]
        self.assertEqual(deliberate(needs, cands, {}, traits={'risk_tolerance': 0.1})[0]['target'], 'pond')
        self.assertEqual(deliberate(needs, cands, {}, traits={'risk_tolerance': 1.0})[0]['target'], '40,0')
    def test_executive_snapshot_and_traits_persist(self):
        ex = dict(goal=dict(key='water_reliable', level='medium', label='Establish reliable access to water'), plan=['craft_canteen','fill_canteen'], alerts=[])
        r = self.brain.observe(self.obs(request_id='x1', decision_id='echo-01-d7', traits=dict(curiosity=0.6, risk_tolerance=0.45), executive=ex))
        self.assertEqual(r['decision_id'], 'echo-01-d7')
        m = Brain(self.db).memory('echo-01')
        self.assertEqual(m['counts']['executive'], 1); self.assertEqual(m['executive']['plan'], ['craft_canteen','fill_canteen'])
        self.assertEqual(m['executive']['traits']['risk_tolerance'], 0.45); self.assertEqual(m['goal_history'][0]['goal'], 'Establish reliable access to water')
        for bad in (dict(curiosity=2), dict(curiosity=True), dict(curiosity=float('nan')), 'brave'):
            with self.assertRaises(ValueError): self.brain.observe(self.obs(request_id='bad-'+str(bad)[:5], traits=bad))
        with self.assertRaises(ValueError): self.brain.observe(self.obs(request_id='bad-ex', executive=['x']))
    def test_old_clients_still_work(self):
        # v0.2 payloads carry no traits, executive or decision id.
        r = self.brain.observe(self.obs(request_id='old')); self.assertEqual(r['action'], 'drink'); self.assertEqual(r['decision_id'], '')
        self.assertIsNone(self.brain.memory('echo-01')['executive'])
    def test_fill_is_a_known_action(self):
        r = self.brain.observe(self.obs(request_id='f1', needs=dict(hunger=0,thirst=0,energy=100,curiosity=0), candidates=[dict(action='fill',target='pond',distance=1,goal_bonus=30)]))
        self.assertEqual((r['action'], r['goal']), ('fill', 'Carry water'))
    def test_invalid_needs(self):
        with self.assertRaises(ValueError): self.brain.observe(self.obs(needs=dict(hunger=101,thirst=0,energy=0,curiosity=0)))

if __name__=='__main__': unittest.main()

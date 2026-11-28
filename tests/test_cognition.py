import sys, tempfile, unittest, json, threading
from pathlib import Path
from urllib.request import urlopen, Request
from http.server import ThreadingHTTPServer
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'server'))
from cognition import Brain, handler_for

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
    def test_invalid_needs(self):
        with self.assertRaises(ValueError): self.brain.observe(self.obs(needs=dict(hunger=101,thirst=0,energy=0,curiosity=0)))

if __name__=='__main__': unittest.main()

"""Local, deterministic cognition service for Project ECHO (stdlib only)."""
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
'''

class Brain:
    def __init__(self, path):
        self.path = path
        with closing(self.connect()) as db:
            db.executescript(SCHEMA)

    def connect(self):
        db = sqlite3.connect(self.path, timeout=10)
        db.row_factory = sqlite3.Row
        db.execute('PRAGMA journal_mode=WAL')
        return db

    def observe(self, o):
        agent, rid = o['agent'], o['request_id']
        needs, candidates = o['needs'], o['candidates']
        if not isinstance(agent, str) or not isinstance(rid, str) or not agent or not rid:
            raise ValueError('invalid identity')
        for k in ('hunger', 'thirst', 'energy', 'curiosity'):
            if not isinstance(needs[k], (int, float)) or not math.isfinite(needs[k]) or not 0 <= needs[k] <= 100:
                raise ValueError('invalid need')
        if len(candidates) > 400 or len(o.get('events', [])) > 1000:
            raise ValueError('too many records')
        now = time.time()
        with closing(self.connect()) as db, db:
            db.execute('BEGIN IMMEDIATE')
            ack = []
            for e in o.get('events', []):
                db.execute('INSERT OR IGNORE INTO episodes VALUES (?,?,?,?,?,?,?)', (agent,e['id'],now,e['action'],e['target'],int(e['success']),json.dumps(e)))
                ack.append(e['id'])
            prior = db.execute('SELECT payload FROM decisions WHERE agent=? AND id=?',(agent,rid)).fetchone()
            if prior:
                return {**json.loads(prior['payload']), 'ack': ack}
            db.execute('INSERT INTO observations VALUES (?,?,?,?)',(agent,rid,now,json.dumps({k:v for k,v in o.items() if k!='events'})))
            for p in o.get('visible', []):
                db.execute('INSERT OR REPLACE INTO places VALUES (?,?,?,?,?,?,?)',(agent,p['id'],p['kind'],p['x'],p['y'],int(p['available']),now))
            # Outcome history is individual to the agent. It adjusts target preferences,
            # but can never create an action that the simulator did not offer.
            history = {r['target']: r['quality'] for r in db.execute('SELECT target, AVG(CASE WHEN success THEN 1.0 ELSE -1.0 END) quality FROM episodes WHERE agent=? GROUP BY target',(agent,))}
            urgency = {'eat': needs['hunger'], 'drink': needs['thirst'], 'rest':100-needs['energy'], 'explore':needs['curiosity']*0.48+12}
            def score(c):
                action = c['action']
                return urgency.get(action,-1000) - 1.5*max(0,float(c['distance'])) + 9*history.get(c['target'],0)
            valid = [c for c in candidates if c['action'] in urgency and (c['action'] not in ('eat','drink') or urgency[c['action']] >= 18)]
            chosen = max(valid, key=score, default={'action':'rest','target':'self','distance':0})
            result = {'request_id':rid,'action':chosen['action'],'target':chosen['target'],'reason':f"{chosen['action']} priority {urgency[chosen['action']]:.0f}; distance {chosen['distance']}; experience adjustment {9*history.get(chosen['target'],0):+.1f}",'expires_in':5}
            db.execute('INSERT INTO decisions VALUES (?,?,?,?)',(agent,rid,now,json.dumps(result)))
            return {**result,'ack':ack}

    def memory(self, agent):
        with closing(self.connect()) as db:
            return { 'agent': agent, 'places':[dict(r) for r in db.execute('SELECT id,kind,x,y,available,last_seen FROM places WHERE agent=? ORDER BY id',(agent,))], 'episodes':[dict(r) for r in db.execute('SELECT id,action,target,success,at FROM episodes WHERE agent=? ORDER BY rowid DESC LIMIT 30',(agent,))] }

def handler_for(brain):
    from urllib.parse import urlparse, parse_qs
    class Handler(BaseHTTPRequestHandler):
        def reply(self, status, data):
            body=json.dumps(data).encode(); self.send_response(status); self.send_header('Content-Type','application/json'); self.send_header('Content-Length',str(len(body))); self.end_headers(); self.wfile.write(body)
        def do_GET(self):
            u=urlparse(self.path)
            if u.path=='/health': self.reply(200,{'status':'ok'})
            elif u.path=='/memory': self.reply(200,brain.memory(parse_qs(u.query).get('agent',['echo-01'])[0]))
            else: self.reply(404,{'error':'not found'})
        def do_POST(self):
            if self.path!='/observe': return self.reply(404,{'error':'not found'})
            try:
                n=int(self.headers.get('Content-Length','0'))
                if not 0<n<=262144: raise ValueError('invalid request size')
                o=json.loads(self.rfile.read(n)); self.reply(200,brain.observe(o))
            except (KeyError,TypeError,ValueError,OverflowError) as e: self.reply(400,{'error':str(e)})
    return Handler

def main():
    p=argparse.ArgumentParser(); p.add_argument('--db',default=str(Path(__file__).with_name('echo.sqlite3'))); p.add_argument('--port',type=int,default=8765); args=p.parse_args()
    server=ThreadingHTTPServer(('127.0.0.1',args.port),handler_for(Brain(args.db)))
    print(f'ECHO cognition listening on http://127.0.0.1:{args.port}',flush=True)
    try: server.serve_forever()
    except KeyboardInterrupt: pass
    finally: server.server_close()

if __name__=='__main__': main()

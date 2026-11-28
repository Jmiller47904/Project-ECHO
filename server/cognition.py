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

GOALS = {'eat':'Satisfy hunger','drink':'Quench thirst','rest':'Recover energy','explore':'Explore unfamiliar territory','gather':'Stockpile materials','inspect':'Investigate something new'}

def DRIVE(v):
    """Survival drives escalate past 55 so a distant necessity wins in time."""
    return v + max(0, v-55)*1.5

def urgencies(needs):
    """Drive strength per action. Mirrored by godot/scripts/cognition/local_policy.gd."""
    drive = DRIVE
    return {'eat': drive(needs['hunger']), 'drink': drive(needs['thirst']), 'rest': 100-needs['energy'],
            'explore': needs['curiosity']*0.48+12, 'inspect': needs['curiosity']*0.6+8,
            'gather': needs['curiosity']*0.15+4}

def affordance(c):
    """Optional quality multiplier the simulator attaches to a candidate (e.g. shelter rest)."""
    try:
        a = float(c.get('affordance', 1.0))
    except (TypeError, ValueError):
        return 1.0
    return min(3.0, max(0.0, a)) if math.isfinite(a) else 1.0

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
            # Only outcome episodes count; perceptual memories ("discovered a bush")
            # are stored but must not bias preferences. v0.1 events have no kind
            # and are treated as outcomes.
            history = {r['target']: r['quality'] for r in db.execute(
                "SELECT target, AVG(CASE WHEN success THEN 1.0 ELSE -1.0 END) quality FROM episodes "
                "WHERE agent=? AND COALESCE(json_extract(payload,'$.kind'),'outcome')='outcome' GROUP BY target", (agent,))}
            urgency = urgencies(needs)
            def drive_of(c):
                # "search" explores in order to satisfy an unmet need and borrows that need's drive.
                if c['action'] == 'search':
                    n = c.get('need')
                    return 0.8*DRIVE(needs[n]) if n in ('hunger','thirst') else -1000
                return urgency.get(c['action'], -1000)
            def score(c):
                return drive_of(c) * affordance(c) - 1.5*max(0, float(c['distance'])) + 9*history.get(c['target'], 0)
            def admissible(c):
                if c['action'] == 'search': return drive_of(c) >= 30
                return c['action'] in urgency and (c['action'] not in ('eat','drink') or needs['hunger' if c['action']=='eat' else 'thirst'] >= 18)
            valid = [c for c in candidates if admissible(c)]
            chosen = max(valid, key=score, default={'action':'rest','target':'self','distance':0})
            goal = GOALS.get(chosen['action'],'Orient') if chosen['action'] != 'search' else 'Search for ' + ('water' if chosen.get('need') == 'thirst' else 'food')
            result = {'request_id':rid,'action':chosen['action'],'target':chosen['target'],'goal':goal,'reason':f"{chosen['action']} priority {drive_of(chosen):.0f} x{affordance(chosen):.2g}; distance {chosen['distance']}; experience adjustment {9*history.get(chosen['target'],0):+.1f}",'expires_in':5}
            db.execute('INSERT INTO decisions VALUES (?,?,?,?)',(agent,rid,now,json.dumps(result)))
            return {**result,'ack':ack}

    def memory(self, agent):
        with closing(self.connect()) as db:
            episodes = []
            for r in db.execute("SELECT id,action,target,success,at,json_extract(payload,'$.kind') kind,json_extract(payload,'$.note') note FROM episodes WHERE agent=? ORDER BY rowid DESC LIMIT 30",(agent,)):
                e = dict(r); e['kind'] = e['kind'] or 'outcome'; episodes.append(e)
            counts = {t: db.execute(f'SELECT COUNT(*) FROM {t} WHERE agent=?',(agent,)).fetchone()[0] for t in ('episodes','places','decisions','observations')}
            return { 'agent': agent, 'places':[dict(r) for r in db.execute('SELECT id,kind,x,y,available,last_seen FROM places WHERE agent=? ORDER BY id',(agent,))], 'episodes':episodes, 'counts':counts }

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

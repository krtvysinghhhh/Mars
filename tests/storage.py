"""Exercise the production SQL files with synthetic data only."""
import json
import platform
import sqlite3
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCHEMA = (ROOT / 'src/001.sql').read_text()
SEARCH = (ROOT / 'src/search.sql').read_text()
PAGE = 'SELECT id,substr(body,1,240) FROM message WHERE session_id=? AND id<? ORDER BY id DESC LIMIT 50'
INSERT = 'INSERT INTO message(session_id,role,body) VALUES (?, ?, ?)'

def setup(path):
    db = sqlite3.connect(path)
    db.execute('PRAGMA journal_mode=WAL')
    db.execute('PRAGMA cache_size=-2048')
    db.executescript(SCHEMA)
    with db:
        for key in ['a', 'b']:
            db.execute('INSERT INTO project VALUES (?,?)', (key,key))
            db.execute('INSERT INTO session(id,project_id,title) VALUES (?,?,?)', (key,key,key))
    return db

def find(db, project, term):
    return db.execute(SEARCH, {'project': project, 'query': term}).fetchall()

class Storage(unittest.TestCase):
    def setUp(self):
        self.db = setup(':memory:')
        self.addCleanup(self.db.close)
        with self.db:
            self.db.executemany(INSERT, [(k,'user','hello Mars') for k in 'ab'])

    def test_scope(self):
        self.assertEqual(find(self.db,'a','Mars'), [(1,'a','hello Mars')])

    def test_edit(self):
        self.db.execute("UPDATE message SET body='edited' WHERE id=1")
        self.assertFalse(find(self.db,'a','Mars'))
        self.assertEqual(len(find(self.db,'a','edited')),1)

    def test_cascade(self):
        self.db.execute("DELETE FROM project WHERE id='a'")
        self.assertEqual(self.db.execute("SELECT rowid FROM search WHERE search MATCH 'Mars'").fetchall(),[(2,)])

    def test_rollback(self):
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.db.execute(INSERT, ('a','user','unfinished'))
            self.db.execute(INSERT, ('nonexistent','user','bad'))
        self.assertFalse(find(self.db,'a','unfinished'))

    def test_pages(self):
        self.db.executemany(INSERT, [('a','assistant','x'*500)]*100)
        first = self.db.execute(PAGE, ('a',103)).fetchall()
        second = self.db.execute(PAGE, ('a',first[-1][0])).fetchall()
        self.assertEqual([v[0] for v in first+second],list(range(102,2,-1)))
        self.assertEqual(len(first[0][1]),240)

def bench():
    with tempfile.TemporaryDirectory() as tmp:
        db = setup(Path(tmp)/'fixture.sqlite')
        try:
            with db:
                db.executemany(INSERT, (('a','user',f'item{i} group{i%1000} '+ 'sample '*30) for i in range(100000)))
            result = {'system': platform.system(),'arch': platform.machine(),'sqlite': sqlite3.sqlite_version,
                          'rows': 100000,'samples': 200,'unit': 'ms'}
            for name, query, expected in [('page',lambda i: db.execute(PAGE,('a',100001-i*50)).fetchall(),50),
                                          ('search',lambda i: find(db,'a',f'group{i}'),50)]:
                times = []
                for i in range(200):
                    start = time.perf_counter_ns()
                    rows = query(i)
                    times.append((time.perf_counter_ns()-start)/1e6)
                    if len(rows)!=expected:
                        raise RuntimeError('Unexpected result count')
                times.sort()
                result[name] = {'p50': times[99],'p95': times[189],'maximum': times[-1]}
            print(json.dumps(result,indent=2))
        finally:
            db.close()

if __name__ == '__main__':
    if sys.argv[1:] == ['bench']:
        bench()
    else:
        unittest.main()

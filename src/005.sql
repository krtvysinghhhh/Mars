BEGIN IMMEDIATE;
CREATE TABLE agent_run(
 id TEXT PRIMARY KEY NOT NULL,
 project_id TEXT NOT NULL REFERENCES project ON DELETE CASCADE,
 session_id TEXT NOT NULL REFERENCES session ON DELETE CASCADE,
 workspace TEXT NOT NULL,
 provider TEXT NOT NULL,
 model TEXT NOT NULL,
 prompt TEXT NOT NULL,
 limits TEXT NOT NULL DEFAULT '',
 error TEXT NOT NULL DEFAULT '',
 state TEXT NOT NULL CHECK(state IN ('running','awaiting_approval','completed','failed','cancelled','interrupted')),
 step INTEGER NOT NULL DEFAULT 0,
 turn_id INTEGER NOT NULL DEFAULT 0,
 created INTEGER NOT NULL DEFAULT (unixepoch()),
 updated INTEGER NOT NULL DEFAULT (unixepoch())
);
CREATE INDEX agent_run_session ON agent_run(project_id,session_id,created);
CREATE UNIQUE INDEX agent_run_one_active ON agent_run(project_id,session_id) WHERE state IN ('running','awaiting_approval');
CREATE TABLE agent_step(
 run_id TEXT NOT NULL REFERENCES agent_run ON DELETE CASCADE,
 step INTEGER NOT NULL CHECK(step>=1),
 role TEXT NOT NULL CHECK(role IN ('assistant','tool')),
 body TEXT NOT NULL DEFAULT '',
 calls TEXT NOT NULL DEFAULT '[]',
 PRIMARY KEY(run_id,step,role)
);
CREATE TABLE agent_call(
 run_id TEXT NOT NULL,
 step INTEGER NOT NULL CHECK(step>=1),
 call_id TEXT NOT NULL,
 name TEXT NOT NULL,
 arguments TEXT NOT NULL,
 digest TEXT NOT NULL,
 state TEXT NOT NULL CHECK(state IN ('unprocessed','pending','approved','denied','executed','failed','cancelled','interrupted')),
 diff TEXT NOT NULL DEFAULT '',
 precondition TEXT NOT NULL DEFAULT '',
 result TEXT NOT NULL DEFAULT '',
 is_error INTEGER NOT NULL DEFAULT 0 CHECK(is_error IN (0,1)),
 PRIMARY KEY(run_id,step,call_id),
 FOREIGN KEY(run_id) REFERENCES agent_run(id) ON DELETE CASCADE
);
CREATE INDEX agent_call_pending ON agent_call(run_id,state,step);
CREATE TABLE policy(
 project_id TEXT NOT NULL REFERENCES project ON DELETE CASCADE,
 action TEXT NOT NULL CHECK(action IN ('write','execute','external')),
 target TEXT NOT NULL,
 decision TEXT NOT NULL CHECK(decision IN ('allow','deny')),
 PRIMARY KEY(project_id,action,target)
);
CREATE TABLE automation(
 id TEXT PRIMARY KEY NOT NULL,
 project_id TEXT NOT NULL REFERENCES project ON DELETE CASCADE,
 name TEXT NOT NULL,
 prompt TEXT NOT NULL,
 interval_seconds INTEGER NOT NULL CHECK(interval_seconds>=60),
 next_due INTEGER NOT NULL,
 enabled INTEGER NOT NULL DEFAULT 0 CHECK(enabled IN (0,1)),
 created INTEGER NOT NULL DEFAULT (unixepoch())
);
CREATE TABLE mcp_server(
 id TEXT PRIMARY KEY NOT NULL,
 project_id TEXT NOT NULL REFERENCES project ON DELETE CASCADE,
 name TEXT NOT NULL,
 transport TEXT NOT NULL CHECK(transport IN ('stdio','http')),
 target TEXT NOT NULL,
 args TEXT NOT NULL DEFAULT '[]',
 enabled INTEGER NOT NULL DEFAULT 1 CHECK(enabled IN (0,1)),
 UNIQUE(project_id,name)
);
PRAGMA user_version=5;
COMMIT;

BEGIN IMMEDIATE;
CREATE TABLE memory(
 project_id TEXT NOT NULL REFERENCES project ON DELETE CASCADE,
 name TEXT NOT NULL CHECK(length(name) BETWEEN 1 AND 200),
 value TEXT NOT NULL CHECK(length(value) BETWEEN 1 AND 4096),
 source TEXT NOT NULL, expires INTEGER,
 PRIMARY KEY(project_id,name)
);
CREATE TABLE task(
 id INTEGER PRIMARY KEY AUTOINCREMENT,
 project_id TEXT NOT NULL REFERENCES project ON DELETE CASCADE,
 description TEXT NOT NULL, due INTEGER NOT NULL,
 state TEXT NOT NULL DEFAULT 'waiting' CHECK(state IN ('waiting','running','done','failed','cancelled')),
 outcome TEXT
);
CREATE INDEX due_tasks ON task(project_id,state,due);
CREATE TABLE source(
 id INTEGER PRIMARY KEY AUTOINCREMENT,
 project_id TEXT NOT NULL REFERENCES project ON DELETE CASCADE,
 title TEXT NOT NULL, body TEXT NOT NULL CHECK(length(body)<=262144)
);
CREATE INDEX source_project ON source(project_id);
PRAGMA user_version=2;
COMMIT;

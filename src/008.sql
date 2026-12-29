BEGIN IMMEDIATE;
CREATE TABLE IF NOT EXISTS project_root(
 project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
 name TEXT NOT NULL, path TEXT NOT NULL, identity TEXT NOT NULL,
 PRIMARY KEY(project_id,name), UNIQUE(project_id,path));
CREATE TABLE IF NOT EXISTS session_focus(
 session_id TEXT PRIMARY KEY NOT NULL REFERENCES session(id) ON DELETE CASCADE,
 wake INTEGER NOT NULL CHECK(wake=-1 OR wake>0));
PRAGMA user_version=8;
COMMIT;

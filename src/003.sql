BEGIN IMMEDIATE;
ALTER TABLE task ADD COLUMN priority INTEGER NOT NULL DEFAULT 0;
ALTER TABLE task ADD COLUMN dependency INTEGER REFERENCES task(id);
ALTER TABLE task ADD COLUMN lease_until INTEGER;
CREATE TABLE task_event(
 seq INTEGER PRIMARY KEY, task_id INTEGER NOT NULL REFERENCES task ON DELETE CASCADE,
 state TEXT NOT NULL, at INTEGER NOT NULL DEFAULT (unixepoch())
);
CREATE TRIGGER task_created AFTER INSERT ON task BEGIN
 INSERT INTO task_event(task_id,state) VALUES(new.id,new.state);
END;
CREATE TRIGGER task_changed AFTER UPDATE OF state ON task WHEN old.state<>new.state BEGIN
 INSERT INTO task_event(task_id,state) VALUES(new.id,new.state);
END;
CREATE INDEX ready ON task(project_id,state,priority DESC,due,id);
CREATE TABLE draft(session_id TEXT PRIMARY KEY NOT NULL REFERENCES session ON DELETE CASCADE,
 body TEXT NOT NULL DEFAULT '', updated INTEGER NOT NULL DEFAULT (unixepoch()));
PRAGMA user_version=3;
COMMIT;

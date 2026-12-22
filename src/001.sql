PRAGMA foreign_keys=ON;
BEGIN IMMEDIATE;
CREATE TABLE project(id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL);
CREATE TABLE session(id TEXT PRIMARY KEY NOT NULL,
 project_id TEXT NOT NULL REFERENCES project ON DELETE CASCADE,
 title TEXT NOT NULL, pinned INTEGER NOT NULL DEFAULT 0 CHECK(pinned IN (0,1)),
 archived INTEGER NOT NULL DEFAULT 0 CHECK(archived IN (0,1)));
CREATE INDEX session_project ON session(project_id,archived,pinned);
CREATE TABLE message(id INTEGER PRIMARY KEY AUTOINCREMENT,
 session_id TEXT NOT NULL REFERENCES session ON DELETE CASCADE,
 role TEXT NOT NULL CHECK(role IN ('user','assistant','tool','system')),
 body TEXT NOT NULL);
CREATE INDEX timeline ON message(session_id,id);
CREATE VIRTUAL TABLE search USING fts5(body,content='message',content_rowid='id');
CREATE TRIGGER add_message AFTER INSERT ON message BEGIN
 INSERT INTO search(rowid,body) VALUES(new.id,new.body);
END;
CREATE TRIGGER remove_message AFTER DELETE ON message BEGIN
 INSERT INTO search(search,rowid,body) VALUES('delete',old.id,old.body);
END;
CREATE TRIGGER edit_message AFTER UPDATE ON message BEGIN
 INSERT INTO search(search,rowid,body) VALUES('delete',old.id,old.body);
 INSERT INTO search(rowid,body) VALUES(new.id,new.body);
END;
PRAGMA user_version=1;
COMMIT;

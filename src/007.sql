BEGIN IMMEDIATE;
ALTER TABLE agent_run ADD COLUMN guard TEXT NOT NULL DEFAULT '';
-- Pre-v7 schedules have no rule row and retain their fixed interval.
CREATE TABLE automation_rule(
 schedule_id TEXT PRIMARY KEY NOT NULL REFERENCES automation(id) ON DELETE CASCADE,
 kind TEXT NOT NULL CHECK(kind IN ('interval','once','wake')),
 zone TEXT NOT NULL CHECK(length(zone) BETWEEN 1 AND 64),
 missed TEXT NOT NULL CHECK(missed IN ('coalesce','skip')),
 retries INTEGER NOT NULL CHECK(retries BETWEEN 0 AND 3)
);
CREATE INDEX automation_ready ON automation(project_id,enabled,next_due,id);
CREATE UNIQUE INDEX task_owner ON task(project_id,id);
-- Keep the audit record when a schedule is deleted. The linked task carries
-- the exact immutable prompt and all state changes, including lease expiry.
CREATE TABLE automation_run(
 entry INTEGER PRIMARY KEY,
 project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
 schedule_id TEXT NOT NULL,
 name TEXT NOT NULL,
 due INTEGER NOT NULL,
 queued_at INTEGER NOT NULL,
 attempt INTEGER NOT NULL CHECK(attempt BETWEEN 0 AND 3),
 task_id INTEGER UNIQUE,
 FOREIGN KEY(project_id,task_id) REFERENCES task(project_id,id) ON DELETE CASCADE,
 UNIQUE(project_id,schedule_id,due,attempt)
);
CREATE INDEX automation_recent ON automation_run(project_id,entry DESC);
PRAGMA user_version=7;
COMMIT;

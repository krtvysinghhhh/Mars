BEGIN IMMEDIATE;
CREATE TABLE IF NOT EXISTS host_environment(
 id TEXT PRIMARY KEY NOT NULL,
 name TEXT NOT NULL,
 transport TEXT NOT NULL,
 endpoint TEXT NOT NULL,
 trust_scope TEXT NOT NULL DEFAULT 'workspace',
 status TEXT NOT NULL DEFAULT 'offline',
 preference INTEGER NOT NULL DEFAULT 100,
 created_at INTEGER NOT NULL,
 updated_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS host_client(
 id TEXT PRIMARY KEY NOT NULL,
 name TEXT NOT NULL,
 role TEXT NOT NULL CHECK(role IN('owner','operator','guest')),
 token_hash TEXT NOT NULL UNIQUE,
 revoked INTEGER NOT NULL DEFAULT 0,
 scopes TEXT NOT NULL DEFAULT '*',
 created_at INTEGER NOT NULL,
 last_seen INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS host_operation(
 request_id TEXT PRIMARY KEY NOT NULL,
 kind TEXT NOT NULL,
 project_id TEXT NOT NULL,
 session_id TEXT NOT NULL,
 env_id TEXT NOT NULL DEFAULT 'local',
 state TEXT NOT NULL CHECK(state IN('queued','running','awaiting_approval','completed','failed','cancelled')),
 payload TEXT NOT NULL DEFAULT '{}',
 partial_output TEXT NOT NULL DEFAULT '',
 result TEXT,
 error TEXT,
 updated_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS host_event(
 seq INTEGER PRIMARY KEY AUTOINCREMENT,
 request_id TEXT NOT NULL,
 project_id TEXT NOT NULL,
 session_id TEXT NOT NULL,
 kind TEXT NOT NULL,
 payload TEXT NOT NULL,
 created_at INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS idx_host_event_req ON host_event(request_id,seq);
CREATE INDEX IF NOT EXISTS idx_host_event_session ON host_event(project_id,session_id,seq);
CREATE TABLE IF NOT EXISTS session_group(
 project_id TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
 name TEXT NOT NULL,
 sort_order INTEGER NOT NULL DEFAULT 0,
 PRIMARY KEY(project_id,name));
CREATE TABLE IF NOT EXISTS session_meta(
 session_id TEXT PRIMARY KEY NOT NULL REFERENCES session(id) ON DELETE CASCADE,
 group_name TEXT NOT NULL DEFAULT '',
 sort_order INTEGER NOT NULL DEFAULT 0,
 goal TEXT NOT NULL DEFAULT '',
 citations TEXT NOT NULL DEFAULT '[]',
 parent_session_id TEXT,
 branch TEXT NOT NULL DEFAULT '',
 pr_ref TEXT NOT NULL DEFAULT '',
 repo_paths TEXT NOT NULL DEFAULT '[]');
CREATE TABLE IF NOT EXISTS workflow_run(
 id TEXT PRIMARY KEY NOT NULL,
 name TEXT NOT NULL,
 version INTEGER NOT NULL DEFAULT 1,
 project_id TEXT NOT NULL,
 session_id TEXT NOT NULL,
 state TEXT NOT NULL CHECK(state IN('pending','running','waiting_approval','waiting_signal','completed','failed','cancelled')),
 step_index INTEGER NOT NULL DEFAULT 0,
 shared_state TEXT NOT NULL DEFAULT '{}',
 pool TEXT NOT NULL DEFAULT 'default',
 parent_id TEXT,
 updated_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS webhook_delivery(
 delivery_id TEXT PRIMARY KEY NOT NULL,
 hook_id TEXT NOT NULL,
 status TEXT NOT NULL,
 payload_hash TEXT NOT NULL,
 received_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS effective_setting(
 scope_kind TEXT NOT NULL CHECK(scope_kind IN('policy','host','project','thread')),
 scope_id TEXT NOT NULL,
 key TEXT NOT NULL,
 value TEXT NOT NULL,
 updated_at INTEGER NOT NULL,
 PRIMARY KEY(scope_kind,scope_id,key));
CREATE TABLE IF NOT EXISTS device_lease(
 device_id TEXT PRIMARY KEY NOT NULL,
 kind TEXT NOT NULL,
 owner_session TEXT NOT NULL,
 host_id TEXT NOT NULL DEFAULT 'local',
 leased_at INTEGER NOT NULL,
 expires_at INTEGER NOT NULL);
PRAGMA user_version=9;
COMMIT;

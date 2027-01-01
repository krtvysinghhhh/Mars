//! Slice G: Inherited settings (`policy > thread > project > host`) with host-side
//! managed-policy enforcement, Mars theme import/export, and opt-in OpenTelemetry span export.

use crate::store::Store;
use rusqlite::{params, OptionalExtension};
use serde_json::{json, Value};
use std::time::{SystemTime, UNIX_EPOCH};

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

impl Store {
    /// Set a scoped setting (`policy`, `host`, `project`, or `thread`).
    /// Host-side enforcement rejects non-policy overrides of any key locked by managed `policy`.
    pub fn set_scoped_setting(
        &self,
        scope_kind: &str,
        scope_id: &str,
        key: &str,
        value: &Value,
    ) -> Result<(), String> {
        if !matches!(scope_kind, "policy" | "host" | "project" | "thread") {
            return Err("Invalid setting scope. Use policy, host, project, or thread.".into());
        }
        if key.trim().is_empty() || key.len() > 128 {
            return Err("Invalid setting key.".into());
        }
        if scope_kind != "policy" {
            let locked: Option<String> = self
                .conn()
                .query_row(
                    "SELECT value FROM effective_setting WHERE scope_kind='policy' AND scope_id='*' AND key=?1",
                    params![key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(|e| e.to_string())?;
            if locked.is_some() {
                return Err(format!(
                    "Setting '{key}' is locked by managed policy and cannot be overridden at {scope_kind} scope."
                ));
            }
        }
        self.conn()
            .execute(
                "INSERT INTO effective_setting(scope_kind,scope_id,key,value,updated_at)
                 VALUES(?1,?2,?3,?4,?5)
                 ON CONFLICT(scope_kind,scope_id,key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
                params![scope_kind, scope_id, key, value.to_string(), now_secs()],
            )
            .map_err(|e| e.to_string())?;
        Ok(())
    }

    /// Resolve effective value for `key` using precedence: `policy > thread > project > host`.
    pub fn resolve_effective_setting(
        &self,
        key: &str,
        host_id: &str,
        project_id: Option<&str>,
        thread_id: Option<&str>,
    ) -> Result<Value, String> {
        let lookup = |kind: &str, id: &str| -> Result<Option<Value>, String> {
            let raw: Option<String> = self
                .conn()
                .query_row(
                    "SELECT value FROM effective_setting WHERE scope_kind=?1 AND scope_id=?2 AND key=?3",
                    params![kind, id, key],
                    |r| r.get(0),
                )
                .optional()
                .map_err(|e| e.to_string())?;
            Ok(raw.and_then(|s| serde_json::from_str(&s).ok()))
        };
        if let Some(v) = lookup("policy", "*")? {
            return Ok(json!({"key": key, "value": v, "source": "policy", "locked": true}));
        }
        if let Some(tid) = thread_id {
            if let Some(v) = lookup("thread", tid)? {
                return Ok(json!({"key": key, "value": v, "source": "thread", "locked": false}));
            }
        }
        if let Some(pid) = project_id {
            if let Some(v) = lookup("project", pid)? {
                return Ok(json!({"key": key, "value": v, "source": "project", "locked": false}));
            }
        }
        if let Some(v) = lookup("host", host_id)? {
            return Ok(json!({"key": key, "value": v, "source": "host", "locked": false}));
        }
        Ok(json!({"key": key, "value": Value::Null, "source": "default", "locked": false}))
    }
}

/// Validate and import an original Mars theme JSON document.
pub fn import_theme_json(raw: &str) -> Result<Value, String> {
    let val: Value = serde_json::from_str(raw).map_err(|_| "Theme file is not valid JSON.")?;
    let name = val["name"]
        .as_str()
        .filter(|s| !s.trim().is_empty() && s.len() <= 64)
        .ok_or("Theme requires a 1–64 character 'name'.")?;
    for color_key in ["background", "surface", "foreground", "accent"] {
        let hex = val["palette"][color_key]
            .as_str()
            .ok_or_else(|| format!("Theme palette missing '{color_key}'."))?;
        if !(hex.starts_with('#')
            && (hex.len() == 7 || hex.len() == 9)
            && hex[1..].chars().all(|c| c.is_ascii_hexdigit()))
        {
            return Err(format!(
                "Theme color '{color_key}' must be #RRGGBB or #RRGGBBAA."
            ));
        }
    }
    Ok(json!({"imported": true, "name": name, "palette": val["palette"]}))
}

/// Build an opt-in OpenTelemetry OTLP span payload containing zero private message content.
pub fn build_otel_span(
    enabled: bool,
    trace_id: &str,
    span_name: &str,
    duration_ms: u64,
    ok: bool,
) -> Option<Value> {
    if !enabled {
        return None;
    }
    Some(json!({
        "traceId": trace_id,
        "name": span_name,
        "durationMs": duration_ms,
        "status": if ok { "OK" } else { "ERROR" },
        "attributes": { "service.name": "mars", "telemetry.opt_in": true }
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inherited_settings_managed_policy_theme_import_and_otel() {
        let db = std::env::temp_dir().join(format!("mars-policy-test-{}.db", std::process::id()));
        let _ = std::fs::remove_file(&db);

        {
            let store = Store::open(&db).unwrap();
            store
                .set_scoped_setting("host", "local", "model.default", &json!("gpt-5"))
                .unwrap();
            store
                .set_scoped_setting(
                    "project",
                    "p1",
                    "model.default",
                    &json!("claude-sonnet-4-6"),
                )
                .unwrap();
            store
                .set_scoped_setting("thread", "t1", "model.default", &json!("smollm2"))
                .unwrap();

            // Managed policy locks cloud.telemetry=false and blocks lower-scope overrides.
            store
                .set_scoped_setting("policy", "*", "cloud.telemetry", &json!(false))
                .unwrap();
            assert!(store
                .set_scoped_setting("thread", "t1", "cloud.telemetry", &json!(true))
                .is_err());
        }

        // Verify persistence and exact precedence after restart.
        let reopened = Store::open(&db).unwrap();
        let eff_thread = reopened
            .resolve_effective_setting("model.default", "local", Some("p1"), Some("t1"))
            .unwrap();
        assert_eq!(eff_thread["value"], "smollm2");
        assert_eq!(eff_thread["source"], "thread");

        let eff_proj = reopened
            .resolve_effective_setting("model.default", "local", Some("p1"), Some("t2"))
            .unwrap();
        assert_eq!(eff_proj["value"], "claude-sonnet-4-6");
        assert_eq!(eff_proj["source"], "project");

        let eff_pol = reopened
            .resolve_effective_setting("cloud.telemetry", "local", Some("p1"), Some("t1"))
            .unwrap();
        assert_eq!(eff_pol["value"], false);
        assert_eq!(eff_pol["locked"], true);

        // Theme import validation & opt-in OTel span.
        let theme = import_theme_json(
            r##"{"name":"Mars Dusk","palette":{"background":"#0e0f12","surface":"#16181d","foreground":"#f2f3f5","accent":"#e86a42"}}"##,
        ).unwrap();
        assert_eq!(theme["imported"], true);
        assert!(import_theme_json(r#"{"name":"Bad","palette":{"background":"red"}}"#).is_err());
        assert!(build_otel_span(false, "t1", "chat", 10, true).is_none());
        assert!(build_otel_span(true, "t1", "chat", 10, true).is_some());

        let _ = std::fs::remove_file(&db);
    }
}

//! Slice D: Thread-bound browser preview & capture ownership, local dev-server
//! discovery, simulator/emulator/device leases, and sandboxed inline visual CSP validation.

use crate::store::Store;
use rusqlite::params;
use serde_json::{json, Value};
use std::net::{SocketAddr, TcpStream};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const COMMON_DEV_PORTS: &[u16] = &[3000, 3001, 4173, 5173, 5174, 8000, 8080, 8888];

fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}

/// Probe common loopback development server ports with a tight 25ms connect timeout.
pub fn discover_dev_servers() -> Value {
    let mut active = Vec::new();
    for &port in COMMON_DEV_PORTS {
        let addr = SocketAddr::from(([127, 0, 0, 1], port));
        if TcpStream::connect_timeout(&addr, Duration::from_millis(25)).is_ok() {
            active.push(json!({
                "port": port,
                "url": format!("http://127.0.0.1:{port}"),
            }));
        }
    }
    json!({"servers": active})
}

/// Enforce that captured browser/window/device content is delivered strictly to its owning thread.
pub fn authorize_capture_delivery(
    owner_session_id: &str,
    target_session_id: &str,
) -> Result<(), String> {
    if owner_session_id.is_empty() || owner_session_id != target_session_id {
        return Err("Capture belongs to a different thread and cannot be delivered here.".into());
    }
    Ok(())
}

/// Validate an inline HTML/Mermaid/LaTeX visual payload against Mars's strict
/// zero-network, zero-host-access sandbox policy and return the wrapped CSP header.
pub fn validate_visual_sandbox(kind: &str, source: &str) -> Result<Value, String> {
    if !matches!(kind, "html" | "mermaid" | "latex" | "mcp-app") {
        return Err("Unsupported visual kind. Use html, mermaid, latex, or mcp-app.".into());
    }
    if source.len() > 128 * 1024 {
        return Err("Visual payload exceeds 128 KiB limit.".into());
    }
    let lower = source.to_ascii_lowercase();
    for forbidden in [
        "file://",
        "window.parent",
        "window.top",
        "document.cookie",
        "localstorage",
        "fetch(",
        "xmlhttprequest",
        "websocket(",
    ] {
        if lower.contains(forbidden) {
            return Err(format!(
                "Visual sandbox rejected host/network primitive: {forbidden}"
            ));
        }
    }
    Ok(json!({
        "kind": kind,
        "csp": "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:;",
        "sandbox_flags": ["allow-same-origin=false", "allow-scripts=false", "allow-forms=false"],
        "teardown_on_close": true,
        "bytes": source.len(),
    }))
}

/// Parse terminal `file:line(:col)` links safely without executing shell commands.
pub fn parse_terminal_link(token: &str) -> Option<Value> {
    let trimmed = token
        .trim()
        .trim_matches(|c| matches!(c, '(' | ')' | ',' | '\'' | '"'));
    let mut parts = trimmed.split(':');
    let file = parts.next()?;
    let line: u32 = parts.next()?.parse().ok()?;
    let col: Option<u32> = parts.next().and_then(|c| c.parse().ok());
    if file.is_empty() || file.contains('\0') || file.starts_with("http") {
        return None;
    }
    Some(json!({"file": file, "line": line, "column": col}))
}

impl Store {
    /// Acquire or renew an exclusive lease on a simulator, emulator, or physical device.
    pub fn acquire_device_lease(
        &self,
        device_id: &str,
        kind: &str,
        owner_session: &str,
        host_id: &str,
        ttl_secs: i64,
    ) -> Result<Value, String> {
        if device_id.is_empty() || owner_session.is_empty() {
            return Err("Device ID and owning session are required.".into());
        }
        let now = now_secs();
        let expires = now + ttl_secs.clamp(30, 3600);
        // Clean expired lease first.
        let _ = self.conn().execute(
            "DELETE FROM device_lease WHERE device_id=?1 AND expires_at<=?2",
            params![device_id, now],
        );
        let existing: Option<String> = self
            .conn()
            .query_row(
                "SELECT owner_session FROM device_lease WHERE device_id=?1",
                params![device_id],
                |r| r.get(0),
            )
            .ok();
        if let Some(holder) = existing {
            if holder != owner_session {
                return Err(format!(
                    "Device {device_id} is currently leased by session {holder}."
                ));
            }
        }
        self.conn()
            .execute(
                "INSERT INTO device_lease(device_id,kind,owner_session,host_id,leased_at,expires_at)
                 VALUES(?1,?2,?3,?4,?5,?6)
                 ON CONFLICT(device_id) DO UPDATE SET expires_at=excluded.expires_at",
                params![device_id, kind, owner_session, host_id, now, expires],
            )
            .map_err(|e| e.to_string())?;
        Ok(
            json!({"device_id": device_id, "kind": kind, "owner_session": owner_session, "expires_at": expires}),
        )
    }

    pub fn release_device_lease(
        &self,
        device_id: &str,
        owner_session: &str,
    ) -> Result<bool, String> {
        let changed = self
            .conn()
            .execute(
                "DELETE FROM device_lease WHERE device_id=?1 AND owner_session=?2",
                params![device_id, owner_session],
            )
            .map_err(|e| e.to_string())?;
        Ok(changed > 0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn capture_isolation_visual_sandbox_terminal_links_and_device_leases() {
        // 1. Thread capture ownership isolation.
        assert!(authorize_capture_delivery("thread-a", "thread-a").is_ok());
        assert!(authorize_capture_delivery("thread-a", "thread-b").is_err());

        // 2. Visual sandbox blocks external fetch/host access and allows clean Mermaid/HTML.
        assert!(validate_visual_sandbox("mermaid", "flowchart LR\nA-->B").is_ok());
        assert!(
            validate_visual_sandbox("html", "<script>fetch('https://evil.example')</script>")
                .is_err()
        );
        assert!(validate_visual_sandbox("html", "<a href='file:///etc/passwd'>x</a>").is_err());

        // 3. Terminal file:line link parsing.
        let link = parse_terminal_link("src/host.rs:42:10").unwrap();
        assert_eq!(link["file"], "src/host.rs");
        assert_eq!(link["line"], 42);
        assert_eq!(link["column"], 10);

        // 4. Exclusive device lease acquisition, conflict rejection, and clean release.
        let db = std::env::temp_dir().join(format!("mars-devices-test-{}.db", std::process::id()));
        let _ = std::fs::remove_file(&db);
        let store = Store::open(&db).unwrap();
        store
            .acquire_device_lease("sim-iphone-16", "ios-simulator", "thread-a", "local", 300)
            .unwrap();
        assert!(store
            .acquire_device_lease("sim-iphone-16", "ios-simulator", "thread-b", "local", 300)
            .is_err());
        assert!(store
            .release_device_lease("sim-iphone-16", "thread-a")
            .unwrap());
        assert!(store
            .acquire_device_lease("sim-iphone-16", "ios-simulator", "thread-b", "local", 300)
            .is_ok());
        let _ = std::fs::remove_file(&db);
    }
}

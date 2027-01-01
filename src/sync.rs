//! Local-first Cloud Sync Outbox, Conflict Resolver, Sensitive-Data Exclusion Filter,
//! and Firebase Spark Free-Tier Quota Estimator.

use serde_json::{json, Value};
use std::collections::{BTreeMap, HashSet};

/// Categories eligible for client-side encrypted cloud synchronization.
pub const ELIGIBLE_CATEGORIES: &[&str] = &[
    "account",
    "preferences",
    "conversation",
    "message",
    "memory",
    "project",
    "prompt",
    "workflow",
    "task",
    "models",
];

/// Device-bound or secret key patterns that must NEVER leave the local Mac.
const FORBIDDEN_PATTERNS: &[&str] = &[
    "api_key",
    "apikey",
    "access_token",
    "refresh_token",
    "id_token",
    "keychain",
    "vault_key",
    "private_key",
    "ssh_key",
    "cookie",
    "secret",
    "password",
    "bookmark_data",
    "local_path",
    "executable_path",
    "approval_grant",
];

/// Strictly filter out device-bound and secret fields before any sync envelope is queued.
pub fn is_sync_eligible(category: &str, key_or_field: &str) -> bool {
    if !ELIGIBLE_CATEGORIES.contains(&category) {
        return false;
    }
    let lower = key_or_field.to_ascii_lowercase();
    !FORBIDDEN_PATTERNS.iter().any(|p| lower.contains(p))
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SyncRecord {
    pub account_uid: String,
    pub record_id: String,
    pub category: String,
    pub revision: u64,
    pub deleted: bool,
    pub device_id: String,
    pub payload_json: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ConflictResolution {
    KeepLocal,
    TakeRemote,
    MergePreserveBoth,
}

/// Resolve concurrent device edits without silently discarding messages or resurrecting deletions.
pub fn resolve_conflict(local: &SyncRecord, remote: &SyncRecord) -> ConflictResolution {
    if local.deleted && !remote.deleted {
        // Deletion tombstone wins over stale offline edits at lower or equal revision.
        if local.revision >= remote.revision {
            return ConflictResolution::KeepLocal;
        }
        return ConflictResolution::TakeRemote;
    }
    if remote.deleted && !local.deleted {
        if remote.revision >= local.revision {
            return ConflictResolution::TakeRemote;
        }
        return ConflictResolution::KeepLocal;
    }
    if local.category == "message" && local.payload_json != remote.payload_json {
        return ConflictResolution::MergePreserveBoth;
    }
    if remote.revision > local.revision {
        ConflictResolution::TakeRemote
    } else if local.revision > remote.revision {
        ConflictResolution::KeepLocal
    } else if remote.device_id > local.device_id {
        ConflictResolution::TakeRemote
    } else {
        ConflictResolution::KeepLocal
    }
}

/// Compute bounded exponential backoff with deterministic jitter for outbox retries.
pub fn retry_backoff_secs(attempt: u32, jitter_seed: u64) -> u64 {
    let base = 2u64.saturating_pow(attempt.min(8));
    let capped = base.min(300);
    let jitter = jitter_seed % ((capped / 4).max(1));
    capped.saturating_add(jitter)
}

/// Account-scoped in-memory transactional outbox with deduplication and isolation.
#[derive(Default)]
pub struct SyncOutbox {
    active_uid: Option<String>,
    pending: BTreeMap<String, SyncRecord>,
    acked: HashSet<String>,
}

impl SyncOutbox {
    pub fn switch_account(&mut self, uid: Option<&str>) {
        // Switching accounts strictly clears in-flight state to prevent cross-account leakage.
        self.pending.clear();
        self.acked.clear();
        self.active_uid = uid.map(str::to_owned);
    }

    pub fn enqueue(&mut self, record: SyncRecord) -> Result<bool, String> {
        let Some(ref active) = self.active_uid else {
            return Err("No active cloud account for sync outbox.".into());
        };
        if &record.account_uid != active {
            return Err("Cross-account sync record rejected.".into());
        }
        if !is_sync_eligible(&record.category, &record.record_id) {
            return Err("Sensitive or device-bound record excluded from cloud sync.".into());
        }
        let op_key = format!("{}:{}", record.record_id, record.revision);
        if self.acked.contains(&op_key) {
            return Ok(false);
        }
        self.pending.insert(record.record_id.clone(), record);
        Ok(true)
    }

    pub fn acknowledge(&mut self, record_id: &str, revision: u64) {
        if let Some(existing) = self.pending.get(record_id) {
            if existing.revision <= revision {
                self.pending.remove(record_id);
            }
        }
        self.acked.insert(format!("{record_id}:{revision}"));
    }

    pub fn pending_count(&self) -> usize {
        self.pending.len()
    }
}

/// Estimate daily Firestore Spark free-tier utilization (50k reads, 20k writes, 20k deletes/day).
pub fn estimate_spark_usage(
    active_users: u64,
    writes_per_user_day: u64,
    reads_per_user_day: u64,
) -> Value {
    let total_writes = active_users.saturating_mul(writes_per_user_day);
    let total_reads = active_users.saturating_mul(reads_per_user_day);
    json!({
        "active_users": active_users,
        "daily_writes": total_writes,
        "daily_reads": total_reads,
        "spark_write_limit": 20_000,
        "spark_read_limit": 50_000,
        "within_spark_free_tier": total_writes <= 20_000 && total_reads <= 50_000,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn sync_outbox_excludes_secrets_isolates_accounts_and_resolves_conflicts() {
        assert!(is_sync_eligible("conversation", "conv-123"));
        assert!(!is_sync_eligible("preferences", "openai_api_key"));
        assert!(!is_sync_eligible("account", "oauth_refresh_token"));
        assert!(!is_sync_eligible("project", "local_path"));
        assert!(!is_sync_eligible("keychain", "vault_key"));

        let mut box_a = SyncOutbox::default();
        box_a.switch_account(Some("uid-alice"));

        let rec = SyncRecord {
            account_uid: "uid-alice".into(),
            record_id: "conv-1".into(),
            category: "conversation".into(),
            revision: 1,
            deleted: false,
            device_id: "mac-1".into(),
            payload_json: r#"{"title":"Hello"}"#.into(),
        };
        assert_eq!(box_a.enqueue(rec.clone()).unwrap(), true);
        assert_eq!(box_a.pending_count(), 1);

        // Cross-account write rejected.
        let mut bob_rec = rec.clone();
        bob_rec.account_uid = "uid-bob".into();
        assert!(box_a.enqueue(bob_rec).is_err());

        // Ack + idempotent replay suppression.
        box_a.acknowledge("conv-1", 1);
        assert_eq!(box_a.pending_count(), 0);
        assert_eq!(box_a.enqueue(rec.clone()).unwrap(), false);

        // Account switch clears outbox completely.
        box_a.switch_account(Some("uid-bob"));
        assert_eq!(box_a.pending_count(), 0);

        // Conflict resolution: messages preserve both; tombstones prevent resurrection.
        let m1 = SyncRecord {
            account_uid: "uid-a".into(),
            record_id: "msg-1".into(),
            category: "message".into(),
            revision: 1,
            deleted: false,
            device_id: "mac-1".into(),
            payload_json: "hi".into(),
        };
        let mut m2 = m1.clone();
        m2.payload_json = "hello".into();
        assert_eq!(
            resolve_conflict(&m1, &m2),
            ConflictResolution::MergePreserveBoth
        );

        let mut tomb = rec.clone();
        tomb.deleted = true;
        tomb.revision = 2;
        assert_eq!(
            resolve_conflict(&rec, &tomb),
            ConflictResolution::TakeRemote
        );

        assert!(retry_backoff_secs(3, 5) >= 8);
        assert_eq!(
            estimate_spark_usage(100, 40, 80)["within_spark_free_tier"],
            true
        );
    }
}

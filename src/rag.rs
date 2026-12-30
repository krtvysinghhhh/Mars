//! Local SQLite document chunking & cosine-similarity RAG retriever with
//! adaptive inline-vs-retrieve budgeting.

use rusqlite::{params, Connection};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::Path;

pub const DEFAULT_CHUNK_CHARS: usize = 512;
pub const DEFAULT_OVERLAP_CHARS: usize = 64;
pub const MAX_DOC_BYTES: usize = 2 * 1024 * 1024;

fn open_rag_db(path: &Path) -> Result<Connection, String> {
    let conn = Connection::open(path).map_err(|_| "Cannot open RAG database.")?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600));
    }
    conn.execute_batch(
        "PRAGMA journal_mode = WAL;
         PRAGMA foreign_keys = ON;
         CREATE TABLE IF NOT EXISTS rag_doc (
             id INTEGER PRIMARY KEY AUTOINCREMENT,
             scope TEXT NOT NULL,
             title TEXT NOT NULL,
             bytes INTEGER NOT NULL,
             created INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS rag_chunk (
             id INTEGER PRIMARY KEY AUTOINCREMENT,
             doc_id INTEGER NOT NULL REFERENCES rag_doc(id) ON DELETE CASCADE,
             seq INTEGER NOT NULL,
             body TEXT NOT NULL
         );
         CREATE INDEX IF NOT EXISTS rag_doc_scope ON rag_doc(scope);
         CREATE INDEX IF NOT EXISTS rag_chunk_doc ON rag_chunk(doc_id);",
    )
    .map_err(|_| "Cannot initialize RAG schema.")?;
    Ok(conn)
}

/// Adaptive decision (inspired by Jan's `resolveAutoInlineBudget`):
/// inline small documents when they fit comfortably inside 75% of remaining tokens.
pub fn should_inline(doc_bytes: usize, remaining_context_tokens: usize) -> bool {
    let est_tokens = doc_bytes.div_ceil(4);
    let budget = (remaining_context_tokens.saturating_mul(3)) / 4;
    est_tokens <= budget && doc_bytes <= 48 * 1024
}

fn chunk_text(text: &str, chunk_chars: usize, overlap_chars: usize) -> Vec<String> {
    let chars: Vec<char> = text.chars().collect();
    if chars.is_empty() {
        return Vec::new();
    }
    let step = chunk_chars.saturating_sub(overlap_chars).max(1);
    let mut chunks = Vec::new();
    let mut start = 0usize;
    while start < chars.len() {
        let end = (start + chunk_chars).min(chars.len());
        let slice: String = chars[start..end].iter().collect();
        if !slice.trim().is_empty() {
            chunks.push(slice);
        }
        if end == chars.len() {
            break;
        }
        start += step;
    }
    chunks
}

fn is_cjk(c: char) -> bool {
    matches!(
        c as u32,
        0x4E00..=0x9FFF | 0x3400..=0x4DBF | 0x3040..=0x30FF | 0xAC00..=0xD7AF
    )
}

/// Unicode-aware lexical tokenizer that preserves full identifiers, splits
/// `camelCase` / `snake_case` code tokens, and indexes CJK unigrams/bigrams.
fn term_vector(text: &str) -> HashMap<String, f64> {
    let mut counts: HashMap<String, f64> = HashMap::new();
    for raw in text.split(|c: char| !c.is_alphanumeric() && c != '_') {
        if raw.is_empty() {
            continue;
        }
        let lower = raw.to_lowercase();
        if lower.chars().count() >= 2 {
            *counts.entry(lower.clone()).or_insert(0.0) += 1.0;
        }
        // Split snake_case and camelCase identifiers into searchable sub-tokens.
        for part in raw.split('_') {
            if part.is_empty() {
                continue;
            }
            let mut buf = String::new();
            let mut prev_lower = false;
            for ch in part.chars() {
                if is_cjk(ch) {
                    if buf.chars().count() >= 2 {
                        *counts.entry(buf.to_lowercase()).or_insert(0.0) += 0.75;
                    }
                    buf.clear();
                    *counts.entry(ch.to_string()).or_insert(0.0) += 1.0;
                    prev_lower = false;
                    continue;
                }
                if ch.is_uppercase() && prev_lower && !buf.is_empty() {
                    if buf.chars().count() >= 2 {
                        *counts.entry(buf.to_lowercase()).or_insert(0.0) += 0.75;
                    }
                    buf.clear();
                }
                buf.push(ch);
                prev_lower = ch.is_lowercase();
            }
            if buf.chars().count() >= 2 {
                let sub = buf.to_lowercase();
                if sub != lower {
                    *counts.entry(sub).or_insert(0.0) += 0.75;
                }
            }
        }
    }
    counts
}

fn cosine(a: &HashMap<String, f64>, b: &HashMap<String, f64>) -> f64 {
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    let mut dot = 0.0;
    let mut norm_a = 0.0;
    let mut norm_b = 0.0;
    for (k, &va) in a {
        norm_a += va * va;
        if let Some(&vb) = b.get(k) {
            dot += va * vb;
        }
    }
    for &vb in b.values() {
        norm_b += vb * vb;
    }
    if norm_a == 0.0 || norm_b == 0.0 {
        0.0
    } else {
        dot / (norm_a.sqrt() * norm_b.sqrt())
    }
}

/// Chunk and index a document under `scope` (e.g. project or session ID).
pub fn index_document(
    db_path: &Path,
    scope: &str,
    title: &str,
    text: &str,
) -> Result<Value, String> {
    if scope.is_empty() || title.is_empty() || text.is_empty() || text.len() > MAX_DOC_BYTES {
        return Err("Invalid RAG document input.".into());
    }
    let mut conn = open_rag_db(db_path)?;
    let chunks = chunk_text(text, DEFAULT_CHUNK_CHARS, DEFAULT_OVERLAP_CHARS);
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let tx = conn
        .transaction()
        .map_err(|_| "Cannot begin RAG transaction.")?;
    tx.execute(
        "INSERT INTO rag_doc(scope, title, bytes, created) VALUES (?1, ?2, ?3, ?4)",
        params![scope, title, text.len() as i64, now],
    )
    .map_err(|_| "Cannot insert RAG document.")?;
    let doc_id = tx.last_insert_rowid();
    for (seq, chunk) in chunks.iter().enumerate() {
        tx.execute(
            "INSERT INTO rag_chunk(doc_id, seq, body) VALUES (?1, ?2, ?3)",
            params![doc_id, seq as i64, chunk],
        )
        .map_err(|_| "Cannot insert RAG chunk.")?;
    }
    tx.commit().map_err(|_| "Cannot commit RAG document.")?;
    Ok(json!({
        "doc_id": doc_id,
        "scope": scope,
        "title": title,
        "chunks": chunks.len(),
        "bytes": text.len(),
    }))
}

/// Search indexed chunks in `scope` by cosine similarity.
pub fn search(
    db_path: &Path,
    scope: &str,
    query: &str,
    limit: usize,
    threshold: f64,
) -> Result<Value, String> {
    let conn = open_rag_db(db_path)?;
    let qv = term_vector(query);
    let mut stmt = conn
        .prepare(
            "SELECT c.id, d.id, d.title, c.seq, c.body
             FROM rag_chunk c
             JOIN rag_doc d ON d.id = c.doc_id
             WHERE d.scope = ?1",
        )
        .map_err(|_| "Cannot query RAG chunks.")?;
    let rows = stmt
        .query_map(params![scope], |row| {
            Ok((
                row.get::<_, i64>(0)?,
                row.get::<_, i64>(1)?,
                row.get::<_, String>(2)?,
                row.get::<_, i64>(3)?,
                row.get::<_, String>(4)?,
            ))
        })
        .map_err(|_| "Cannot read RAG rows.")?;

    let mut hits: Vec<(f64, i64, i64, String, i64, String)> = Vec::new();
    for row in rows.flatten() {
        let score = cosine(&qv, &term_vector(&row.4));
        if score >= threshold {
            hits.push((score, row.0, row.1, row.2, row.3, row.4));
        }
    }
    hits.sort_by(|a, b| b.0.total_cmp(&a.0));
    hits.truncate(limit.clamp(1, 20));
    Ok(Value::Array(
        hits.into_iter()
            .map(|(score, chunk_id, doc_id, title, seq, body)| {
                json!({
                    "score": (score * 1000.0).round() / 1000.0,
                    "chunk_id": chunk_id,
                    "doc_id": doc_id,
                    "title": title,
                    "seq": seq,
                    "body": body,
                })
            })
            .collect(),
    ))
}

pub fn list(db_path: &Path, scope: &str) -> Result<Value, String> {
    let conn = open_rag_db(db_path)?;
    let mut stmt = conn
        .prepare(
            "SELECT d.id, d.title, d.bytes, d.created, COUNT(c.id)
             FROM rag_doc d LEFT JOIN rag_chunk c ON c.doc_id = d.id
             WHERE d.scope = ?1 GROUP BY d.id ORDER BY d.created DESC",
        )
        .map_err(|_| "Cannot list RAG docs.")?;
    let rows = stmt
        .query_map(params![scope], |r| {
            Ok(json!({
                "id": r.get::<_, i64>(0)?,
                "title": r.get::<_, String>(1)?,
                "bytes": r.get::<_, i64>(2)?,
                "created": r.get::<_, i64>(3)?,
                "chunks": r.get::<_, i64>(4)?,
            }))
        })
        .map_err(|_| "Cannot read RAG docs.")?;
    Ok(Value::Array(rows.flatten().collect()))
}

pub fn delete(db_path: &Path, scope: &str, doc_id: i64) -> Result<Value, String> {
    let conn = open_rag_db(db_path)?;
    let removed = conn
        .execute(
            "DELETE FROM rag_doc WHERE id = ?1 AND scope = ?2",
            params![doc_id, scope],
        )
        .map_err(|_| "Cannot delete RAG doc.")?;
    Ok(json!({"deleted": removed > 0}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rag_indexes_retrieves_and_deletes_chunks() {
        let db = std::env::temp_dir().join(format!("mars-rag-{}.sqlite", std::process::id()));
        let _ = std::fs::remove_file(&db);
        let idx = index_document(
            &db,
            "proj1",
            "architecture.md",
            "Mars uses SQLCipher encryption and macOS Keychain for private vaults. \
             Local inference runs on Apple Silicon Metal with llama-server and MLX.",
        )
        .unwrap();
        let doc_id = idx["doc_id"].as_i64().unwrap();
        let hits = search(&db, "proj1", "SQLCipher Keychain vault", 3, 0.1).unwrap();
        assert_eq!(hits.as_array().unwrap().len(), 1);
        assert!(hits[0]["score"].as_f64().unwrap() > 0.2);
        assert_eq!(delete(&db, "proj1", doc_id).unwrap()["deleted"], true);
        let _ = std::fs::remove_file(&db);
    }
}

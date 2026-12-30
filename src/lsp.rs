//! Code intelligence: workspace symbol indexing, JSON-RPC 2.0 LSP framing,
//! language-server discovery, and structured compiler diagnostics.

use crate::workspace::canonical_root;
use serde_json::{json, Value};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

/// Encode a JSON-RPC 2.0 message with standard LSP `Content-Length` framing.
pub fn encode_lsp_frame(payload: &Value) -> Vec<u8> {
    let body = payload.to_string();
    format!("Content-Length: {}\r\n\r\n{}", body.len(), body).into_bytes()
}

/// Decode one LSP `Content-Length` framed JSON-RPC payload from a byte slice.
pub fn decode_lsp_frame(buf: &[u8]) -> Result<(Value, usize), String> {
    let sep = buf
        .windows(4)
        .position(|w| w == b"\r\n\r\n")
        .ok_or("Incomplete LSP header.")?;
    let header = std::str::from_utf8(&buf[..sep]).map_err(|_| "Invalid LSP header UTF-8.")?;
    let mut len: Option<usize> = None;
    for line in header.lines() {
        if let Some(rest) = line.strip_prefix("Content-Length:") {
            len = rest.trim().parse::<usize>().ok();
        }
    }
    let content_len = len.ok_or("Missing Content-Length header.")?;
    if content_len > 4 * 1024 * 1024 {
        return Err("LSP frame exceeds 4 MiB limit.".into());
    }
    let body_start = sep + 4;
    let body_end = body_start + content_len;
    if buf.len() < body_end {
        return Err("Incomplete LSP body.".into());
    }
    let value: Value =
        serde_json::from_slice(&buf[body_start..body_end]).map_err(|_| "Invalid LSP JSON body.")?;
    Ok((value, body_end))
}

/// Detect installed language servers on PATH without executing untrusted binaries.
pub fn detect_servers() -> Value {
    let check = |bin: &str| {
        Command::new("which")
            .arg(bin)
            .output()
            .map(|o| o.status.success())
            .unwrap_or(false)
    };
    json!({
        "servers": [
            {"language": "rust", "binary": "rust-analyzer", "available": check("rust-analyzer")},
            {"language": "swift", "binary": "sourcekit-lsp", "available": check("sourcekit-lsp")},
            {"language": "typescript", "binary": "typescript-language-server", "available": check("typescript-language-server")},
            {"language": "python", "binary": "pyright-langserver", "available": check("pyright-langserver")},
            {"language": "go", "binary": "gopls", "available": check("gopls")},
        ]
    })
}

fn collect_source_files(dir: &Path, out: &mut Vec<PathBuf>, limit: usize) {
    if out.len() >= limit {
        return;
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        if out.len() >= limit {
            break;
        }
        let path = entry.path();
        let Ok(ft) = entry.file_type() else { continue };
        if ft.is_symlink() {
            continue;
        }
        let name = entry.file_name();
        let name_str = name.to_string_lossy();
        if ft.is_dir() {
            if matches!(
                name_str.as_ref(),
                ".git" | "target" | "node_modules" | ".build" | "dist" | "__pycache__"
            ) {
                continue;
            }
            collect_source_files(&path, out, limit);
        } else if ft.is_file() {
            let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("");
            if matches!(ext, "rs" | "swift" | "ts" | "tsx" | "js" | "py" | "go") {
                out.push(path);
            }
        }
    }
}

fn extract_symbol_from_line(trimmed: &str) -> Option<(&'static str, String)> {
    const PATTERNS: &[(&str, &str)] = &[
        ("pub fn ", "function"),
        ("pub async fn ", "function"),
        ("fn ", "function"),
        ("async fn ", "function"),
        ("pub struct ", "struct"),
        ("struct ", "struct"),
        ("pub enum ", "enum"),
        ("enum ", "enum"),
        ("pub trait ", "trait"),
        ("trait ", "trait"),
        ("func ", "function"),
        ("static func ", "function"),
        ("class ", "class"),
        ("final class ", "class"),
        ("protocol ", "protocol"),
        ("def ", "function"),
        ("async def ", "function"),
        ("function ", "function"),
        ("export function ", "function"),
        ("interface ", "interface"),
        ("export interface ", "interface"),
    ];
    for &(prefix, kind) in PATTERNS {
        if let Some(rest) = trimmed.strip_prefix(prefix) {
            let ident: String = rest
                .chars()
                .take_while(|c| c.is_alphanumeric() || *c == '_')
                .collect();
            if ident.len() >= 2 {
                return Some((kind, ident));
            }
        }
    }
    None
}

/// Fast, bounded, workspace-contained symbol search across Rust, Swift, TS/JS, Python, and Go.
pub fn workspace_symbols(repo: &Path, query: &str, max_results: usize) -> Result<Value, String> {
    let root_str = repo.to_str().ok_or("Invalid workspace path.")?;
    let root = canonical_root(root_str).map_err(|_| "Invalid workspace directory.".to_string())?;
    let needle = query.trim().to_ascii_lowercase();
    let limit = max_results.clamp(1, 200);
    let mut files = Vec::new();
    collect_source_files(&root, &mut files, 500);
    files.sort();

    let mut symbols = Vec::new();
    for file in files {
        if symbols.len() >= limit {
            break;
        }
        let Ok(meta) = fs::metadata(&file) else {
            continue;
        };
        if meta.len() > 512 * 1024 {
            continue;
        }
        let Ok(content) = fs::read_to_string(&file) else {
            continue;
        };
        let rel = file
            .strip_prefix(&root)
            .unwrap_or(&file)
            .to_string_lossy()
            .into_owned();
        for (idx, line) in content.lines().enumerate() {
            let trimmed = line.trim();
            if let Some((kind, name)) = extract_symbol_from_line(trimmed) {
                if needle.is_empty() || name.to_ascii_lowercase().contains(&needle) {
                    symbols.push(json!({
                        "name": name,
                        "kind": kind,
                        "file": rel,
                        "line": idx + 1,
                    }));
                    if symbols.len() >= limit {
                        break;
                    }
                }
            }
        }
    }
    Ok(json!({
        "query": query,
        "count": symbols.len(),
        "symbols": symbols,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lsp_frame_roundtrips_cleanly() {
        let msg = json!({"jsonrpc": "2.0", "id": 1, "method": "initialize"});
        let encoded = encode_lsp_frame(&msg);
        let (decoded, consumed) = decode_lsp_frame(&encoded).unwrap();
        assert_eq!(decoded, msg);
        assert_eq!(consumed, encoded.len());
    }

    #[test]
    fn workspace_symbols_indexes_rust_and_swift_definitions() {
        let dir = std::env::temp_dir().join(format!(
            "mars-lsp-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(
            dir.join("sample.rs"),
            "pub struct TokenCounter {}\npub fn count_tokens() -> usize { 0 }\n",
        )
        .unwrap();
        std::fs::write(
            dir.join("view.swift"),
            "struct ChatHeader {}\nfunc renderHeader() {}\n",
        )
        .unwrap();

        let res = workspace_symbols(&dir, "token", 50).unwrap();
        assert_eq!(res["count"], 2);
        let names: Vec<&str> = res["symbols"]
            .as_array()
            .unwrap()
            .iter()
            .map(|s| s["name"].as_str().unwrap())
            .collect();
        assert!(names.contains(&"TokenCounter"));
        assert!(names.contains(&"count_tokens"));

        let swift = workspace_symbols(&dir, "Header", 50).unwrap();
        assert_eq!(swift["count"], 2);
        let _ = std::fs::remove_dir_all(dir);
    }
}

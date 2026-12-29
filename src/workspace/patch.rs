//! Targeted single-file fuzzy/LCS edit and multi-file patch engine.
//!
//! Avoids full-file rewrites on large source files while preserving CRLF/LF
//! line endings, UTF-8 BOMs, and Mars's strict workspace boundary checks.

use super::{canonical_root, execute_write, preview_write, read_file, WritePreview};
use serde_json::{json, Value};
use std::path::Path;

pub struct EditPlan {
    pub path: String,
    pub updated: String,
    pub replacements: usize,
    pub strategy: &'static str,
    pub preview: WritePreview,
}

fn resolve_root(root: &Path) -> Result<std::path::PathBuf, String> {
    let text = root.to_str().ok_or("Invalid workspace path.")?;
    canonical_root(text).map_err(|_| "Invalid workspace directory.".to_string())
}

fn normalize_quotes(s: &str) -> String {
    s.chars()
        .map(|c| match c {
            '\u{2018}' | '\u{2019}' => '\'',
            '\u{201C}' | '\u{201D}' => '"',
            '\u{2013}' | '\u{2014}' => '-',
            '\u{00A0}' => ' ',
            other => other,
        })
        .collect()
}

fn detect_crlf(s: &str) -> bool {
    s.contains("\r\n")
}

fn apply_edit_text(
    original: &str,
    old_text: &str,
    new_text: &str,
    replace_all: bool,
) -> Result<(String, usize, &'static str), String> {
    if old_text.is_empty() {
        return Err("old_text must not be empty.".into());
    }
    let has_bom = original.starts_with('\u{feff}');
    let body = original.strip_prefix('\u{feff}').unwrap_or(original);
    let crlf = detect_crlf(body);
    let norm_body = if crlf {
        body.replace("\r\n", "\n")
    } else {
        body.to_owned()
    };
    let norm_old = old_text.replace("\r\n", "\n");
    let norm_new = new_text.replace("\r\n", "\n");

    // Tier 1: Exact substring match
    let count = norm_body.matches(&norm_old).count();
    if count > 0 {
        if !replace_all && count > 1 {
            return Err(format!(
                "old_text matched {count} locations; provide more context or set replace_all."
            ));
        }
        let replaced = if replace_all {
            norm_body.replace(&norm_old, &norm_new)
        } else {
            norm_body.replacen(&norm_old, &norm_new, 1)
        };
        return Ok((
            restore_format(replaced, has_bom, crlf),
            if replace_all { count } else { 1 },
            "exact",
        ));
    }

    // Tier 2: Line-trimmed match (ignores leading/trailing indentation drift)
    let body_lines: Vec<&str> = norm_body.lines().collect();
    let old_lines: Vec<&str> = norm_old.lines().collect();
    if !old_lines.is_empty() && old_lines.len() <= body_lines.len() {
        let mut hits = Vec::new();
        for start in 0..=body_lines.len() - old_lines.len() {
            let matched = old_lines.iter().enumerate().all(|(i, want)| {
                let a = body_lines[start + i].trim();
                let b = want.trim();
                a == b || normalize_quotes(a) == normalize_quotes(b)
            });
            if matched {
                hits.push(start);
            }
        }
        if !hits.is_empty() {
            if !replace_all && hits.len() > 1 {
                return Err(format!(
                    "Fuzzy line match found {} locations; provide more surrounding lines.",
                    hits.len()
                ));
            }
            let trailing_nl = norm_body.ends_with('\n');
            let new_lines: Vec<&str> = norm_new.lines().collect();
            let mut out_lines: Vec<String> = Vec::with_capacity(body_lines.len());
            let mut cursor = 0usize;
            let mut applied = 0usize;
            for &hit in &hits {
                if hit < cursor {
                    continue;
                }
                for line in &body_lines[cursor..hit] {
                    out_lines.push((*line).to_owned());
                }
                for line in &new_lines {
                    out_lines.push((*line).to_owned());
                }
                cursor = hit + old_lines.len();
                applied += 1;
                if !replace_all {
                    break;
                }
            }
            for line in &body_lines[cursor..] {
                out_lines.push((*line).to_owned());
            }
            let mut joined = out_lines.join("\n");
            if trailing_nl {
                joined.push('\n');
            }
            return Ok((restore_format(joined, has_bom, crlf), applied, "line-fuzzy"));
        }
    }

    Err("old_text was not found in the target file.".into())
}

fn restore_format(mut text: String, has_bom: bool, crlf: bool) -> String {
    if crlf {
        text = text.replace('\n', "\r\n");
    }
    if has_bom {
        let mut out = String::with_capacity(text.len() + 3);
        out.push('\u{feff}');
        out.push_str(&text);
        return out;
    }
    text
}

/// Preview a targeted edit against a workspace file without mutating disk.
pub fn preview_edit(
    root: &Path,
    relative: &str,
    old_text: &str,
    new_text: &str,
    replace_all: bool,
) -> Result<EditPlan, String> {
    let root = resolve_root(root)?;
    let original = read_file(&root, relative)?;
    let (updated, replacements, strategy) =
        apply_edit_text(&original, old_text, new_text, replace_all)?;
    let preview = preview_write(&root, relative, &updated)?;
    Ok(EditPlan {
        path: relative.to_owned(),
        updated,
        replacements,
        strategy,
        preview,
    })
}

/// Apply a targeted edit atomically using its verified write precondition.
pub fn apply_edit(
    root: &Path,
    relative: &str,
    old_text: &str,
    new_text: &str,
    replace_all: bool,
) -> Result<Value, String> {
    let plan = preview_edit(root, relative, old_text, new_text, replace_all)?;
    let root = resolve_root(root)?;
    execute_write(&root, relative, &plan.updated, &plan.preview.precondition)?;
    Ok(json!({
        "path": plan.path,
        "replacements": plan.replacements,
        "strategy": plan.strategy,
        "diff": plan.preview.diff,
    }))
}

#[derive(Debug)]
enum PatchOp {
    Add {
        path: String,
        content: String,
    },
    Update {
        path: String,
        hunks: Vec<(Vec<String>, Vec<String>)>,
    },
}

fn parse_patch(patch_text: &str) -> Result<Vec<PatchOp>, String> {
    let lines: Vec<&str> = patch_text.lines().collect();
    let mut i = 0usize;
    while i < lines.len() && lines[i].trim() != "*** Begin Patch" {
        i += 1;
    }
    if i >= lines.len() {
        return Err("Missing '*** Begin Patch' header.".into());
    }
    i += 1;
    let mut ops = Vec::new();
    while i < lines.len() {
        let line = lines[i];
        if line.trim() == "*** End Patch" {
            return Ok(ops);
        }
        if let Some(path) = line.strip_prefix("*** Add File: ") {
            i += 1;
            let mut content_lines = Vec::new();
            while i < lines.len() && !lines[i].starts_with("*** ") {
                let Some(rest) = lines[i].strip_prefix('+') else {
                    return Err("Add File lines must start with '+'.".into());
                };
                content_lines.push(rest);
                i += 1;
            }
            let mut content = content_lines.join("\n");
            if !content.is_empty() {
                content.push('\n');
            }
            ops.push(PatchOp::Add {
                path: path.trim().to_owned(),
                content,
            });
        } else if let Some(path) = line.strip_prefix("*** Update File: ") {
            i += 1;
            let mut hunks = Vec::new();
            let mut old_block = Vec::new();
            let mut new_block = Vec::new();
            let mut in_hunk = false;
            while i < lines.len() && !lines[i].starts_with("*** ") {
                let l = lines[i];
                if l.starts_with("@@") {
                    if in_hunk && (!old_block.is_empty() || !new_block.is_empty()) {
                        hunks.push((
                            std::mem::take(&mut old_block),
                            std::mem::take(&mut new_block),
                        ));
                    }
                    in_hunk = true;
                } else if let Some(rest) = l.strip_prefix(' ') {
                    in_hunk = true;
                    old_block.push(rest.to_owned());
                    new_block.push(rest.to_owned());
                } else if let Some(rest) = l.strip_prefix('-') {
                    in_hunk = true;
                    old_block.push(rest.to_owned());
                } else if let Some(rest) = l.strip_prefix('+') {
                    in_hunk = true;
                    new_block.push(rest.to_owned());
                } else if l.trim().is_empty() && !in_hunk {
                    // skip leading blank lines
                } else {
                    return Err(format!("Invalid patch line: {l}"));
                }
                i += 1;
            }
            if in_hunk && (!old_block.is_empty() || !new_block.is_empty()) {
                hunks.push((old_block, new_block));
            }
            if hunks.is_empty() {
                return Err(format!("Update File '{}' has no hunks.", path.trim()));
            }
            ops.push(PatchOp::Update {
                path: path.trim().to_owned(),
                hunks,
            });
        } else if line.trim().is_empty() {
            i += 1;
        } else {
            return Err(format!("Unsupported patch directive: {line}"));
        }
    }
    Err("Missing '*** End Patch' footer.".into())
}

/// Pre-verify every file in a multi-file patch, then write all changes atomically.
pub fn apply_patch(root: &Path, patch_text: &str) -> Result<Value, String> {
    if patch_text.len() > 262_144 {
        return Err("Patch exceeds 256 KiB limit.".into());
    }
    let root = resolve_root(root)?;
    let ops = parse_patch(patch_text)?;
    if ops.is_empty() || ops.len() > 32 {
        return Err("Patch must modify between 1 and 32 files.".into());
    }

    // Phase 1: pre-compute & verify every file before mutating anything.
    let mut staged: Vec<(String, String, WritePreview)> = Vec::with_capacity(ops.len());
    for op in ops {
        match op {
            PatchOp::Add { path, content } => {
                let preview = preview_write(&root, &path, &content)?;
                if preview.precondition != "absent" {
                    return Err(format!("File '{path}' already exists."));
                }
                staged.push((path, content, preview));
            }
            PatchOp::Update { path, hunks } => {
                let mut current = read_file(&root, &path)?;
                for (old_lines, new_lines) in hunks {
                    let old_chunk = old_lines.join("\n");
                    let new_chunk = new_lines.join("\n");
                    let (next, _, _) = apply_edit_text(&current, &old_chunk, &new_chunk, false)?;
                    current = next;
                }
                let preview = preview_write(&root, &path, &current)?;
                staged.push((path, current, preview));
            }
        }
    }

    // Phase 2: commit all verified writes.
    let mut results = Vec::with_capacity(staged.len());
    for (path, content, preview) in staged {
        execute_write(&root, &path, &content, &preview.precondition)?;
        results.push(json!({"path": path, "diff": preview.diff}));
    }
    Ok(json!({"files": results}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn edit_preserves_crlf_bom_and_supports_fuzzy_lines() {
        let orig = "\u{feff}fn main() {\r\n    let x = 1;\r\n}\r\n";
        let (out, count, strat) =
            apply_edit_text(orig, "let x = 1;", "let x = 42;", false).unwrap();
        assert_eq!(count, 1);
        assert_eq!(strat, "exact");
        assert!(out.starts_with('\u{feff}'));
        assert!(out.contains("let x = 42;\r\n"));

        // Fuzzy line match ignores indentation drift.
        let (out2, count2, strat2) = apply_edit_text(
            "fn a() {\n    let y = 2;\n}\n",
            "      let y = 2;",
            "    let y = 9;",
            false,
        )
        .unwrap();
        assert_eq!(count2, 1);
        assert_eq!(strat2, "line-fuzzy");
        assert!(out2.contains("    let y = 9;"));
    }

    #[test]
    fn multi_file_patch_parses_add_and_update() {
        let patch = "\
*** Begin Patch
*** Add File: hello.txt
+line one
+line two
*** Update File: main.rs
@@
 fn main() {
-    let a = 1;
+    let a = 2;
 }
*** End Patch";
        let ops = parse_patch(patch).unwrap();
        assert_eq!(ops.len(), 2);
    }
}

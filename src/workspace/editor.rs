//! User-initiated edits, bound to the loaded revision and the exact diff
//! reviewed in the current project. Agent permissions are never granted here.
use super::*;
use serde_json::{json, Value};

pub fn edit(
    root: &Path,
    project: &str,
    session: &str,
    path: &str,
    revision: &str,
    approval: &str,
    proposed: Option<&str>,
) -> Result<Value, String> {
    let meta = root.symlink_metadata().map_err(|_| "Folder unavailable.")?;
    let (dev, ino) = crate::platform::fs::metadata_id(&meta);
    let scope = json!([project, session, root, dev, ino, path]);
    let stamp = |state: &str| {
        crate::policy::hex(&Sha256::digest(
            json!([scope, state]).to_string().as_bytes(),
        ))
    };
    if proposed.is_none() {
        if revision != "-" || !matches!(approval, "open" | "new") {
            return Err("Invalid file request.".into());
        }
        let (source, state) = match read_file(root, path) {
            Ok(_) if approval == "new" => {
                return Err("That file already exists. Open it instead.".into())
            }
            Ok(text) => {
                if text.len() > MAX_WRITE_BYTES
                    || text
                        .chars()
                        .any(|c| unsafe_display(c) && !matches!(c, '\r' | '\t' | '\n'))
                {
                    return Err(
                        "Use a smaller UTF-8 file without ambiguous control characters.".into(),
                    );
                }
                let state = precondition(Some(text.as_bytes()));
                (text, state)
            }
            Err(e) if approval == "new" && e == "File not found." => {
                (String::new(), precondition(None))
            }
            Err(e) => return Err(e),
        };
        return Ok(json!({"path":path,"revision":stamp(&state),"text":source}));
    }
    let content = proposed.ok_or_else(|| "Missing proposed file content.".to_string())?;
    let preview = preview_write(root, path, content)?;
    if stamp(&preview.precondition) != revision {
        return Err("The file or workspace changed. Reopen it before editing.".into());
    }
    if preview.diff.is_empty() {
        return Err("No changes to review.".into());
    }
    let next = stamp(&precondition(Some(content.as_bytes())));
    let pin = crate::policy::hex(&Sha256::digest(
        json!([revision, next]).to_string().as_bytes(),
    ));
    if approval == "review" {
        return Ok(json!({"path":path,"revision":revision,"diff":preview.diff,"pin":pin}));
    }
    if approval != pin {
        return Err("The proposed edit changed. Review the diff again.".into());
    }
    execute_write(root, path, content, &preview.precondition)?;
    Ok(json!({"path":path,"revision":next,"saved":true}))
}

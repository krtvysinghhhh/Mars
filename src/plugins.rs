//! Declarative, capability-based plugins. Generated code never executes:
//! a manifest is data interpreted by the bounded step engine below.
use crate::workspace;
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs,
    path::{Path, PathBuf},
    time::{SystemTime, UNIX_EPOCH},
};

const MAX_MANIFEST: usize = 64 * 1024;
const MAX_TEXT: usize = 256 * 1024;
const MAX_OUTPUT: usize = 256 * 1024;
const KNOWN_PERMISSIONS: [&str; 3] = ["files.read", "text.transform", "docs.analyze"];
const MANIFEST_KEYS: [&str; 11] = [
    "id",
    "name",
    "description",
    "version",
    "author",
    "runtime",
    "entry",
    "min_mars",
    "permissions",
    "tools",
    "limits",
];
const DENIED_KEYS: [&str; 12] = [
    "exec",
    "shell",
    "command",
    "network",
    "url",
    "http",
    "token",
    "key",
    "credential",
    "script",
    "code",
    "endpoint",
];

fn err<T>(message: &str) -> Result<T, String> {
    Err(message.to_string())
}

fn valid_id(id: &str) -> bool {
    id.len() >= 3
        && id.len() <= 64
        && id.as_bytes()[0].is_ascii_lowercase()
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        && !id.ends_with('-')
}

fn denied_keys(value: &Value) -> bool {
    match value {
        Value::Object(map) => map
            .iter()
            .any(|(k, v)| DENIED_KEYS.contains(&k.to_ascii_lowercase().as_str()) || denied_keys(v)),
        Value::Array(list) => list.iter().any(denied_keys),
        _ => false,
    }
}

fn parse(text: &str) -> Result<Value, String> {
    if text.len() > MAX_MANIFEST || text.trim().is_empty() {
        return err("manifest too large or empty");
    }
    serde_json::from_str(text).map_err(|_| "manifest is not valid JSON".to_string())
}

pub fn checksum(manifest: &Value) -> String {
    let mut canonical = manifest.clone();
    if let Value::Object(map) = &mut canonical {
        map.remove("checksum");
    }
    let text = serde_json::to_string(&canonical).unwrap_or_default();
    crate::policy::hex(&Sha256::digest(text.as_bytes()))
}

fn step_permission(op: &str) -> Option<&'static str> {
    match op {
        "count_files" => Some("files.read"),
        "transform_text" => Some("text.transform"),
        "analyze_text" => Some("docs.analyze"),
        _ => None,
    }
}

pub fn validate(manifest: &Value) -> Result<Value, String> {
    let obj = manifest.as_object().ok_or("manifest must be an object")?;
    if denied_keys(manifest) {
        return err("manifest requests a forbidden capability");
    }
    if obj
        .keys()
        .any(|k| !MANIFEST_KEYS.contains(&k.as_str()) && k != "checksum")
    {
        return err("manifest has unknown fields");
    }
    for field in MANIFEST_KEYS {
        if !obj.contains_key(field) {
            return err("manifest is missing a required field");
        }
    }
    let id = obj
        .get("id")
        .and_then(Value::as_str)
        .ok_or("invalid plugin id")?;
    if !valid_id(id) {
        return err("invalid plugin id");
    }
    for field in ["name", "description", "author"] {
        let text = obj
            .get(field)
            .and_then(Value::as_str)
            .ok_or("invalid text field")?;
        if text.is_empty() || text.len() > 512 {
            return err("invalid text field");
        }
    }
    let version = obj
        .get("version")
        .and_then(Value::as_str)
        .ok_or("invalid version")?;
    let parts: Vec<&str> = version.split('.').collect();
    if parts.len() != 3
        || parts
            .iter()
            .any(|p| p.is_empty() || !p.bytes().all(|b| b.is_ascii_digit()))
    {
        return err("invalid version");
    }
    if obj.get("runtime").and_then(Value::as_str) != Some("declarative-1")
        || obj.get("entry").and_then(Value::as_str) != Some("main")
    {
        return err("unsupported runtime");
    }
    if obj
        .get("min_mars")
        .and_then(Value::as_str)
        .is_none_or(|s| s.is_empty() || s.len() > 32)
    {
        return err("invalid min_mars");
    }
    let permissions = obj
        .get("permissions")
        .and_then(Value::as_array)
        .ok_or("permissions must be an array")?;
    if permissions.len() > KNOWN_PERMISSIONS.len()
        || permissions
            .iter()
            .any(|p| !p.as_str().is_some_and(|s| KNOWN_PERMISSIONS.contains(&s)))
    {
        return err("unknown or excess permissions");
    }
    let limits = obj.get("limits").ok_or("missing limits")?;
    let max_output = limits
        .get("max_output_bytes")
        .and_then(Value::as_u64)
        .unwrap_or(65536);
    if max_output == 0 || max_output > MAX_OUTPUT as u64 {
        return err("invalid output limit");
    }
    if let Some(timeout) = limits.get("timeout_ms").and_then(Value::as_u64) {
        if timeout == 0 || timeout > 10_000 {
            return err("invalid timeout limit");
        }
    }
    let tools = obj
        .get("tools")
        .and_then(Value::as_array)
        .ok_or("tools must be an array")?;
    if tools.is_empty() || tools.len() > 16 {
        return err("invalid tool count");
    }
    for tool in tools {
        let fields = tool.as_object().ok_or("invalid tool")?;
        if fields
            .keys()
            .any(|k| !["name", "description", "steps"].contains(&k.as_str()))
        {
            return err("tool has unknown fields");
        }
        let name = tool
            .get("name")
            .and_then(Value::as_str)
            .ok_or("invalid tool name")?;
        let valid_name = name.len() >= 2
            && name.len() <= 48
            && name.as_bytes()[0].is_ascii_lowercase()
            && name
                .bytes()
                .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_');
        if !valid_name {
            return err("invalid tool name");
        }
        if tool
            .get("description")
            .and_then(Value::as_str)
            .is_none_or(|s| s.is_empty() || s.len() > 512)
        {
            return err("invalid tool description");
        }
        let steps = tool
            .get("steps")
            .and_then(Value::as_array)
            .ok_or("steps must be an array")?;
        if steps.is_empty() || steps.len() > 8 {
            return err("invalid step count");
        }
        for step in steps {
            let fields = step.as_object().ok_or("invalid step")?;
            let op = step
                .get("op")
                .and_then(Value::as_str)
                .ok_or("step missing op")?;
            let needed = step_permission(op).ok_or("unknown step operation")?;
            if !permissions.iter().any(|p| p == needed) {
                return err("step permission was not requested");
            }
            match op {
                "count_files" => {
                    if fields
                        .keys()
                        .any(|k| !["op", "extensions", "max_depth"].contains(&k.as_str()))
                    {
                        return err("count_files has unknown fields");
                    }
                    if let Some(value) = fields.get("extensions") {
                        let exts = value.as_array().ok_or("invalid extensions")?;
                        if exts.len() > 32
                            || exts.iter().any(|e| {
                                !e.as_str().is_some_and(|s| {
                                    !s.is_empty()
                                        && s.len() <= 16
                                        && s.bytes().all(|b| b.is_ascii_alphanumeric())
                                })
                            })
                        {
                            return err("invalid extensions");
                        }
                    }
                    if let Some(value) = fields.get("max_depth") {
                        let depth = value.as_u64().ok_or("invalid depth")?;
                        if depth > 6 {
                            return err("invalid max_depth");
                        }
                    }
                }
                "transform_text" => {
                    if fields
                        .keys()
                        .any(|k| !["op", "operation", "from", "to"].contains(&k.as_str()))
                    {
                        return err("transform_text has unknown fields");
                    }
                    let operation = step
                        .get("operation")
                        .and_then(Value::as_str)
                        .ok_or("invalid operation")?;
                    if ![
                        "uppercase",
                        "lowercase",
                        "trim_lines",
                        "replace",
                        "reverse_lines",
                    ]
                    .contains(&operation)
                    {
                        return err("invalid operation");
                    }
                    if operation == "replace"
                        && (step
                            .get("from")
                            .and_then(Value::as_str)
                            .is_none_or(|s| s.is_empty() || s.len() > 256)
                            || step
                                .get("to")
                                .and_then(Value::as_str)
                                .is_none_or(|s| s.len() > 256))
                    {
                        return err("invalid replace bounds");
                    }
                }
                _ => {
                    if fields
                        .keys()
                        .any(|k| !["op", "operation", "limit"].contains(&k.as_str()))
                    {
                        return err("analyze_text has unknown fields");
                    }
                    let operation = step
                        .get("operation")
                        .and_then(Value::as_str)
                        .ok_or("invalid operation")?;
                    if !["word_count", "headings", "first_lines", "reading_stats"]
                        .contains(&operation)
                    {
                        return err("invalid operation");
                    }
                    if let Some(limit) = step.get("limit").and_then(Value::as_u64) {
                        if limit == 0 || limit > 1000 {
                            return err("invalid limit");
                        }
                    }
                }
            }
        }
    }
    Ok(json!({
        "ok": true,
        "id": id,
        "checksum": checksum(manifest),
        "permissions": permissions,
        "tools": tools.iter().filter_map(|t| t.get("name").and_then(Value::as_str)).collect::<Vec<_>>(),
    }))
}

fn plugin_dir(root: &Path, id: &str) -> Result<PathBuf, String> {
    if !valid_id(id) {
        return err("invalid plugin id");
    }
    let dir = root.join(id);
    for item in [root, dir.as_path()] {
        if item.is_symlink() || (item.exists() && !item.is_dir()) {
            return err("invalid plugin directory");
        }
    }
    Ok(dir)
}

// Reuse the same bounded descriptor-relative reads and conditional writes
// as workspace edits. Registry files must be regular, single-link files.
fn state(dir: &Path, name: &str, value: &str) -> Result<(), String> {
    let expected = workspace::preview_write(dir, name, value)?.precondition;
    workspace::execute_write(dir, name, value, &expected).map(|_| ())
}

fn audit(root: &Path, id: &str, action: &str, ok: bool) {
    let dir = root.join(id);
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let mut text = workspace::read_file(&dir, "audit.log").unwrap_or_default();
    text.push_str(&format!(
        "{now} {action} {}\n",
        if ok { "ok" } else { "failed" }
    ));
    if text.len() > 65_536 {
        let mut start = text.len() - 32768;
        while !text.is_char_boundary(start) {
            start += 1;
        }
        text.drain(..start);
    }
    let _ = state(&dir, "audit.log", &text);
}

fn versions(dir: &Path) -> Vec<u64> {
    let mut out = Vec::new();
    if let Ok(entries) = fs::read_dir(dir) {
        for entry in entries.flatten() {
            if !entry.file_type().is_ok_and(|kind| kind.is_dir()) {
                continue;
            }
            let name = entry.file_name().to_string_lossy().to_string();
            if let Some(n) = name.strip_prefix('v') {
                if let Ok(n) = n.parse::<u64>() {
                    out.push(n);
                }
            }
        }
    }
    out.sort_unstable();
    out
}

fn current_version(dir: &Path) -> Result<u64, String> {
    let text = workspace::read_file(dir, "current").map_err(|_| "plugin not installed")?;
    text.trim()
        .strip_prefix('v')
        .and_then(|n| n.parse::<u64>().ok())
        .ok_or("plugin state is malformed".to_string())
}

fn load_current(root: &Path, id: &str) -> Result<(Value, u64), String> {
    let dir = plugin_dir(root, id)?;
    let version = current_version(&dir)?;
    Ok((load_version(&dir, id, version)?, version))
}

fn load_version(dir: &Path, id: &str, version: u64) -> Result<Value, String> {
    let text = workspace::read_file(dir, &format!("v{version}/manifest.json"))
        .map_err(|_| "plugin manifest missing")?;
    let manifest = parse(&text)?;
    validate(&manifest)?;
    if manifest["id"] != id || stored_checksum(&manifest)? != checksum(&manifest) {
        return err("plugin integrity check failed");
    }
    Ok(manifest)
}

fn stored_checksum(manifest: &Value) -> Result<String, String> {
    Ok(manifest
        .get("checksum")
        .and_then(Value::as_str)
        .ok_or("stored checksum missing")?
        .to_string())
}

pub fn install(root: &Path, text: &str) -> Result<Value, String> {
    let mut manifest = parse(text)?;
    let report = validate(&manifest)?;
    let sum = report
        .get("checksum")
        .and_then(Value::as_str)
        .ok_or_else(|| "missing checksum".to_string())?
        .to_string();
    manifest
        .as_object_mut()
        .ok_or("manifest must be an object")?
        .insert("checksum".into(), Value::String(sum.clone()));
    let id = manifest
        .get("id")
        .and_then(Value::as_str)
        .ok_or_else(|| "missing plugin id".to_string())?
        .to_string();
    if !root.is_absolute() || root.is_symlink() {
        return err("invalid plugin root");
    }
    fs::create_dir_all(root).map_err(|_| "cannot create plugin registry")?;
    let dir = plugin_dir(root, &id)?;
    fs::create_dir_all(&dir).map_err(|_| "cannot create plugin directory")?;
    let next = versions(&dir)
        .last()
        .copied()
        .unwrap_or(0)
        .checked_add(1)
        .ok_or("version limit")?;
    let stage = dir.join(format!(".stage-{next}-{}", std::process::id()));
    let target = dir.join(format!("v{next}"));
    let body = serde_json::to_string(&manifest).map_err(|_| "encoding failed")?;
    if body.len() > MAX_MANIFEST {
        return err("stored manifest exceeds limit");
    }
    fs::create_dir(&stage).map_err(|_| "cannot stage plugin")?;
    workspace::execute_write(&stage, "manifest.json", &body, "absent")?;
    if target.exists() {
        let _ = fs::remove_dir_all(&stage);
        return err("plugin version already exists");
    }
    fs::rename(&stage, &target).map_err(|_| "cannot install plugin")?;
    state(&dir, "current", &format!("v{next}")).map_err(|_| "cannot activate plugin")?;
    if next == 1 {
        workspace::execute_write(&dir, "enabled", "1", "absent")?;
    }
    audit(root, &id, "install", true);
    Ok(json!({"id": id, "version": next, "checksum": sum}))
}

pub fn list(root: &Path) -> Result<Value, String> {
    let mut out = Vec::new();
    if root.is_symlink() {
        return err("invalid plugin root");
    }
    if !root.is_dir() {
        return Ok(Value::Array(out));
    }
    let mut ids: Vec<String> = fs::read_dir(root)
        .map_err(|_| "cannot list plugins")?
        .flatten()
        .filter(|e| e.path().is_dir())
        .map(|e| e.file_name().to_string_lossy().to_string())
        .filter(|n| valid_id(n))
        .collect();
    ids.sort();
    for id in ids {
        let dir = root.join(&id);
        let Ok((manifest, dir_version)) = load_current(root, &id) else {
            continue;
        };
        let enabled = workspace::read_file(&dir, "enabled")
            .map(|s| s.trim() == "1")
            .unwrap_or(false);
        out.push(json!({
            "id": id,
            "name": manifest["name"],
            "description": manifest["description"],
            "version": manifest["version"],
            "installed_version": dir_version,
            "enabled": enabled,
            "checksum": stored_checksum(&manifest).ok(),
            "permissions": manifest["permissions"],
            "tools": manifest.get("tools").and_then(Value::as_array).map(|t| t.iter().map(|x| x["name"].clone()).collect::<Vec<_>>()).unwrap_or_default(),
        }));
    }
    Ok(Value::Array(out))
}

pub fn set_enabled(root: &Path, id: &str, enabled: bool) -> Result<Value, String> {
    let dir = plugin_dir(root, id)?;
    load_current(root, id)?;
    state(&dir, "enabled", if enabled { "1" } else { "0" })
        .map_err(|_| "cannot update plugin state")?;
    audit(root, id, "set_enabled", true);
    Ok(json!({"id": id, "enabled": enabled}))
}

pub fn remove(root: &Path, id: &str) -> Result<Value, String> {
    let dir = plugin_dir(root, id)?;
    if !dir.is_dir() {
        return err("plugin not found");
    }
    fs::remove_dir_all(&dir).map_err(|_| "cannot remove plugin")?;
    Ok(json!({"id": id, "removed": true}))
}

pub fn rollback(root: &Path, id: &str) -> Result<Value, String> {
    let dir = plugin_dir(root, id)?;
    let current = current_version(&dir)?;
    let previous = versions(&dir)
        .into_iter()
        .filter(|n| *n < current)
        .max()
        .ok_or("no earlier version")?;
    load_version(&dir, id, previous)?;
    state(&dir, "current", &format!("v{previous}")).map_err(|_| "cannot roll back plugin")?;
    audit(root, id, "rollback", true);
    Ok(json!({"id": id, "version": previous}))
}

fn run_steps(
    tools: &[Value],
    tool_name: &str,
    input: &Value,
    max_output: usize,
) -> Result<Value, String> {
    let tool = tools
        .iter()
        .find(|t| t["name"] == tool_name)
        .ok_or("unknown tool")?;
    let raw = input.get("text").and_then(Value::as_str);
    if raw.is_some_and(|value| value.len() > MAX_TEXT) {
        return err("text too large");
    }
    let mut text = raw.map(str::to_owned);
    let mut result: Value = Value::Null;
    for step in tool
        .get("steps")
        .and_then(Value::as_array)
        .ok_or("invalid steps")?
    {
        match step.get("op").and_then(Value::as_str) {
            Some("transform_text") => {
                let current = text.clone().ok_or("text input required")?;
                let transformed = match step.get("operation").and_then(Value::as_str) {
                    Some("uppercase") => current.to_uppercase(),
                    Some("lowercase") => current.to_lowercase(),
                    Some("trim_lines") => current
                        .lines()
                        .map(str::trim)
                        .collect::<Vec<_>>()
                        .join("\n"),
                    Some("reverse_lines") => current.lines().rev().collect::<Vec<_>>().join("\n"),
                    Some("replace") => {
                        let from = step
                            .get("from")
                            .and_then(Value::as_str)
                            .ok_or("missing pattern")?;
                        let to = step
                            .get("to")
                            .and_then(Value::as_str)
                            .ok_or("missing substitution")?;
                        if to.len() > from.len()
                            && current.matches(from).count()
                                > (MAX_TEXT - current.len()) / (to.len() - from.len())
                        {
                            return err("transformed text too large");
                        }
                        current.replace(from, to)
                    }
                    _ => return err("invalid operation"),
                };
                if transformed.len() > MAX_TEXT {
                    return err("transformed text too large");
                }
                text = Some(transformed);
                result = Value::Null;
            }
            Some("analyze_text") => {
                let current = text.clone().ok_or("text input required")?;
                let limit = step.get("limit").and_then(Value::as_u64).unwrap_or(100) as usize;
                result = match step.get("operation").and_then(Value::as_str) {
                    Some("word_count") => {
                        let words = current.split_whitespace().count();
                        let lines = current.lines().count();
                        json!({"words": words, "lines": lines, "chars": current.chars().count()})
                    }
                    Some("headings") => json!({"headings": current
                        .lines()
                        .filter(|l| l.trim_start().starts_with('#'))
                        .take(limit)
                        .collect::<Vec<_>>()}),
                    Some("first_lines") => json!({"lines": current
                        .lines()
                        .take(limit)
                        .collect::<Vec<_>>()}),
                    Some("reading_stats") => {
                        let words = current.split_whitespace().count();
                        json!({"words": words, "minutes": (words as f64 / 200.0).ceil()})
                    }
                    _ => return err("invalid operation"),
                };
            }
            Some("count_files") => {
                let root_text = input
                    .get("root")
                    .and_then(Value::as_str)
                    .ok_or("root folder required")?;
                let root = Path::new(root_text);
                if !root.is_absolute() || !root.is_dir() {
                    return err("invalid root folder");
                }
                let max_depth = step.get("max_depth").and_then(Value::as_u64).unwrap_or(4) as usize;
                let extensions: Vec<String> = step
                    .get("extensions")
                    .and_then(Value::as_array)
                    .map(|list| {
                        list.iter()
                            .filter_map(|e| e.as_str().map(|s| s.to_ascii_lowercase()))
                            .collect()
                    })
                    .unwrap_or_default();
                let mut files = 0u64;
                let mut bytes = 0u64;
                let mut by_ext: BTreeMap<String, u64> = BTreeMap::new();
                let mut stack: Vec<(PathBuf, usize)> = vec![(root.to_path_buf(), 0)];
                let mut visited = 0;
                while let Some((path, depth)) = stack.pop() {
                    let entries = fs::read_dir(&path).map_err(|_| "cannot read folder")?;
                    for entry in entries {
                        let entry = entry.map_err(|_| "cannot inspect entry")?;
                        visited += 1;
                        if visited > 25000 {
                            return err("entry limit reached");
                        }
                        let kind = entry.file_type().map_err(|_| "cannot inspect entry")?;
                        if kind.is_symlink() {
                            continue;
                        }
                        if kind.is_dir() {
                            if depth < max_depth {
                                stack.push((entry.path(), depth + 1));
                            }
                        } else if kind.is_file() {
                            if files >= 10_000 {
                                return err("file limit reached");
                            }
                            let ext = entry
                                .path()
                                .extension()
                                .map(|e| e.to_string_lossy().to_ascii_lowercase())
                                .unwrap_or_default();
                            if !extensions.is_empty() && !extensions.contains(&ext) {
                                continue;
                            }
                            files += 1;
                            bytes = bytes
                                .checked_add(
                                    entry.metadata().map_err(|_| "missing metadata")?.len(),
                                )
                                .ok_or("file sizes overflow")?;
                            *by_ext.entry(ext).or_insert(0) += 1;
                        }
                    }
                }
                result = json!({"files": files, "bytes": bytes, "by_extension": by_ext});
            }
            _ => return err("unknown step operation"),
        }
    }
    if let Some(current) = &text {
        if tool
            .get("steps")
            .and_then(Value::as_array)
            .map(|s| {
                s.last().and_then(|l| l.get("op").and_then(Value::as_str)) == Some("transform_text")
            })
            .unwrap_or(false)
        {
            result = json!({"text": current});
        }
    }
    let encoded = serde_json::to_string(&result).unwrap_or_default();
    if encoded.len() > max_output {
        return err("plugin output too large");
    }
    Ok(result)
}

pub fn run(root: &Path, id: &str, tool_name: &str, input: &Value) -> Result<Value, String> {
    let (manifest, version) = load_current(root, id)?;
    let dir = plugin_dir(root, id)?;
    if workspace::read_file(&dir, "enabled")?.trim() != "1" {
        return err("plugin is disabled");
    }
    if input
        .get("text")
        .and_then(Value::as_str)
        .is_some_and(|t| t.len() > MAX_TEXT)
    {
        return err("input too large");
    }
    let max_output = manifest
        .get("limits")
        .and_then(|v| v.get("max_output_bytes"))
        .and_then(Value::as_u64)
        .unwrap_or(65536) as usize;
    let tools = manifest
        .get("tools")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let result = run_steps(&tools, tool_name, input, max_output);
    audit(root, id, "run", result.is_ok());
    Ok(json!({"id": id, "version": version, "tool": tool_name, "result": result?}))
}

pub fn test(manifest_text: &str, input: &Value) -> Result<Value, String> {
    let manifest = parse(manifest_text)?;
    validate(&manifest)?;
    let tools = manifest
        .get("tools")
        .and_then(Value::as_array)
        .cloned()
        .unwrap_or_default();
    let first = tools.first().ok_or("no tools")?;
    let name = first
        .get("name")
        .and_then(Value::as_str)
        .ok_or("invalid tool")?;
    let max_output = manifest
        .get("limits")
        .and_then(|v| v.get("max_output_bytes"))
        .and_then(Value::as_u64)
        .unwrap_or(65536) as usize;
    let result = run_steps(&tools, name, input, max_output)?;
    Ok(json!({"ok": true, "tool": name, "result": result}))
}

/// Bridge used by CLI dispatch to keep main.rs thin.
pub fn dispatch_check() {
    let _: Map<String, Value> = Map::new();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn review_optional_limit() {
        let mut m = manifest();
        m["permissions"] = json!(["docs.analyze"]);
        m["tools"][0]["steps"][0] = json!({"op":"analyze_text","operation":"word_count"});
        assert!(validate(&m).is_ok());
    }

    fn manifest() -> Value {
        json!({
            "id": "source-stats", "name": "Source Stats", "description": "Counts source files",
            "version": "1.0.0", "author": "Mars Test", "runtime": "declarative-1",
            "entry": "main", "min_mars": "0.1.0",
            "permissions": ["files.read"],
            "tools": [{"name": "count", "description": "Count files",
                "steps": [{"op": "count_files", "extensions": ["rs"], "max_depth": 3}]}],
            "limits": {"max_output_bytes": 65536},
        })
    }

    #[test]
    fn validation_rejects_escalation_and_unknown_ops() {
        assert!(validate(&manifest()).is_ok());
        let mut bad = manifest();
        bad["tools"][0]["steps"][0]["op"] = "exec".into();
        assert!(validate(&bad).is_err());
        let mut bad = manifest();
        bad["permissions"] = json!(["network"]);
        assert!(validate(&bad).is_err());
        let mut bad = manifest();
        bad["shell"] = "rm -rf".into();
        assert!(validate(&bad).is_err());
        let mut bad = manifest();
        bad["tools"][0]["steps"][0] = json!({"op": "transform_text", "operation": "uppercase"});
        assert!(validate(&bad).is_err());
    }

    #[test]
    fn declarative_pipeline_installs_runs_and_rolls_back() {
        let root = std::env::temp_dir()
            .canonicalize()
            .unwrap()
            .join(format!("mars-plugins-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let fixture = root.join("fixture");
        fs::create_dir_all(fixture.join("sub")).unwrap();
        fs::write(fixture.join("a.rs"), "fn main() {}").unwrap();
        fs::write(fixture.join("sub/b.rs"), "fn x() {}").unwrap();
        fs::write(fixture.join("notes.txt"), "ignore").unwrap();
        let text = manifest().to_string();
        let root_text = root.to_string_lossy().to_string();
        let report = test(&text, &json!({"root": fixture.to_string_lossy()})).unwrap();
        assert_eq!(report["result"]["files"], 2);
        install(Path::new(&root_text), &text).unwrap();
        let renamed = manifest()
            .to_string()
            .replacen("Source Stats", "Source Stats Two", 1);
        install(Path::new(&root_text), &renamed).unwrap();
        let out = run(
            Path::new(&root_text),
            "source-stats",
            "count",
            &json!({"root": fixture.to_string_lossy()}),
        )
        .unwrap();
        assert_eq!(out["result"]["bytes"], 21);
        let back = rollback(Path::new(&root_text), "source-stats").unwrap();
        assert_eq!(back["version"], 1);
        remove(Path::new(&root_text), "source-stats").unwrap();
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn reject_partial_tools_and_bound_expansion() {
        let mut plugin = manifest();
        plugin["tools"][0]["steps"][0] = json!({"op":"count_files"});
        assert!(validate(&plugin).is_ok());
        plugin["tools"][0]["steps"][0] = json!({});
        assert!(validate(&plugin).is_err());
        plugin["tools"][0] = json!({});
        assert!(validate(&plugin).is_err());
        let tool = json!({"name":"big","steps":[{"op":"transform_text","operation":"replace","from":"a","to":"aa"}]});
        assert!(run_steps(
            &[tool],
            "big",
            &json!({"text":"a".repeat(MAX_TEXT)}),
            MAX_OUTPUT
        )
        .is_err());
    }

    #[test]
    fn text_plugins_stay_within_permissions() {
        let plugin = json!({
            "id": "shout", "name": "Shout", "description": "Uppercase text",
            "version": "0.1.0", "author": "Mars Test", "runtime": "declarative-1",
            "entry": "main", "min_mars": "0.1.0", "permissions": ["text.transform"],
            "tools": [{"name": "shout", "description": "Uppercase",
                "steps": [{"op": "transform_text", "operation": "uppercase"}]}],
            "limits": {"max_output_bytes": 65536},
        });
        let out = test(&plugin.to_string(), &json!({"text": "hello"})).unwrap();
        assert_eq!(out["result"]["text"], "HELLO");
    }
}

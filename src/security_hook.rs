//! Non-blocking code security guidance hook (inspired by Hermes `security-guidance`)
//! and auto-formatter detection after workspace edits.

use serde_json::{json, Value};
use std::path::Path;
use std::process::Command;

const RULES: &[(&str, &str)] = &[
    ("eval(", "Dynamic eval() can execute untrusted input."),
    ("exec(", "Dynamic exec() can execute untrusted code."),
    (
        "pickle.load",
        "pickle.load() can execute arbitrary code on untrusted data.",
    ),
    ("yaml.load(", "Use yaml.safe_load() instead of yaml.load()."),
    (
        "verify=False",
        "Disabling TLS certificate verification exposes traffic to MITM.",
    ),
    (
        "dangerouslySetInnerHTML",
        "dangerouslySetInnerHTML risks XSS unless sanitized.",
    ),
    (
        "innerHTML =",
        "Direct innerHTML assignment risks XSS unless sanitized.",
    ),
    (
        "os.system(",
        "os.system() invokes a shell; prefer direct argv subprocess calls.",
    ),
    (
        "shell=True",
        "subprocess(..., shell=True) risks shell injection.",
    ),
    (
        "chmod 777",
        "World-writable 777 permissions weaken local isolation.",
    ),
    (
        "0.0.0.0",
        "Binding 0.0.0.0 exposes a local service to the entire LAN.",
    ),
    (
        concat!("-----BEGIN ", "PRIVATE KEY-----"),
        "Private key material detected inside source file.",
    ),
    (
        concat!("-----BEGIN RSA ", "PRIVATE KEY-----"),
        "RSA private key material detected inside source file.",
    ),
    (
        "sk-ant-api",
        "Possible hardcoded Anthropic API key detected.",
    ),
    ("sk-proj-", "Possible hardcoded OpenAI API key detected."),
    (
        "sk-or-v1-",
        "Possible hardcoded OpenRouter API key detected.",
    ),
    (
        "ghp_",
        "Possible hardcoded GitHub personal access token detected.",
    ),
];

/// Inspect written/patched code and return non-blocking security warnings.
pub fn inspect_content(path: &str, content: &str) -> Vec<String> {
    let mut warnings = Vec::new();
    for (pattern, message) in RULES {
        if content.contains(pattern) {
            warnings.push(format!("{path}: {message}"));
        }
    }
    warnings
}

/// Detect the appropriate local formatter for a file extension, if installed.
pub fn detect_formatter(path: &Path) -> Option<(&'static str, Vec<&'static str>)> {
    let ext = path
        .extension()
        .and_then(|e| e.to_str())?
        .to_ascii_lowercase();
    let (bin, args): (&'static str, Vec<&'static str>) = match ext.as_str() {
        "rs" => ("rustfmt", vec!["--edition", "2021"]),
        "swift" => ("swift-format", vec!["format", "--in-place"]),
        "ts" | "tsx" | "js" | "jsx" | "json" | "css" => ("prettier", vec!["--write"]),
        "py" => ("ruff", vec!["format"]),
        "go" => ("gofmt", vec!["-w"]),
        _ => return None,
    };
    let installed = Command::new("which")
        .arg(bin)
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false);
    installed.then_some((bin, args))
}

/// Format a file in-place if a matching local formatter is installed.
pub fn format_if_available(path: &Path) -> Value {
    let Some((bin, args)) = detect_formatter(path) else {
        return json!({"formatted": false, "formatter": null});
    };
    let ok = Command::new(bin)
        .args(&args)
        .arg(path)
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false);
    json!({"formatted": ok, "formatter": bin})
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn flags_unsafe_patterns_without_false_positives() {
        assert!(inspect_content("clean.rs", "fn add(a: i32, b: i32) -> i32 { a + b }").is_empty());
        let hits = inspect_content(
            "bad.py",
            "data = pickle.load(f)\nrequests.get(u, verify=False)\n",
        );
        assert_eq!(hits.len(), 2);
    }
}

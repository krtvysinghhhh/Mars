use mars_core::local::plan;
use std::io::Cursor;

fn metadata(embedding: u32) -> Vec<u8> {
    let mut bytes = b"GGUF".to_vec();
    bytes.extend(3u32.to_le_bytes());
    bytes.extend(1u64.to_le_bytes());
    bytes.extend(6u64.to_le_bytes());
    fn text(bytes: &mut Vec<u8>, s: &str) {
        bytes.extend((s.len() as u64).to_le_bytes());
        bytes.extend(s.as_bytes())
    }
    text(&mut bytes, "general.architecture");
    bytes.extend(8u32.to_le_bytes());
    text(&mut bytes, "llama");
    for (key, value) in [
        ("context_length", 4096),
        ("embedding_length", embedding),
        ("block_count", 8),
        ("attention.head_count", 8),
        ("attention.head_count_kv", 4),
    ] {
        text(&mut bytes, &format!("llama.{key}"));
        bytes.extend(4u32.to_le_bytes());
        bytes.extend(value.to_le_bytes());
    }
    bytes.extend([0; 128]);
    bytes
}

#[test]
fn plans_use_model_dimensions_and_reject_oversubscription() {
    let m = metadata(512);
    let p = plan(Cursor::new(&m), 1024 * 1024 * 1024, 8 << 30).unwrap();
    assert_eq!(p.context, 2048);
    assert_eq!(p.kv_bytes, 8 * 256 * 4 * 2048);
    for smaller in [1024, 512] {
        let ram = 2 * ((1 << 30) + (512 << 20) + 8 * 256 * 4 * smaller);
        assert_eq!(
            plan(Cursor::new(&m), 1 << 30, ram).unwrap().context,
            smaller
        );
    }
    assert!(plan(Cursor::new(&m), 5 << 30, 8 << 30).is_err());
    assert!(plan(Cursor::new(&m), u64::MAX, 8 << 30).is_err());
    assert!(plan(Cursor::new(metadata(0)), 2048, 8 << 30).is_err());
}
#[test]
fn hostile_or_truncated_metadata_is_rejected() {
    let mut m = metadata(512);
    for n in 0..m.len() - 128 {
        assert!(plan(Cursor::new(&m[..n]), 4096, 8 << 30).is_err());
    }
    m[24..32].copy_from_slice(&u64::MAX.to_le_bytes());
    assert!(plan(Cursor::new(m), 4096, 8 << 30).is_err());
}

#[cfg(unix)]
#[test]
fn worker_pipe_and_digest_contract() {
    use sha2::{Digest, Sha256};
    use std::{
        fs,
        io::Write,
        os::unix::fs::PermissionsExt,
        process::{Command, Stdio},
    };
    let dir = std::env::temp_dir()
        .canonicalize()
        .unwrap()
        .join(format!("mars-gguf-{}", std::process::id()));
    fs::create_dir(&dir).unwrap();
    let worker = dir.join("llama-cli");
    fs::write(
        &worker,
        br#"#!/bin/sh
test -z "$MARS_SECRET" && test "$1" = -m && test "$3" = -f && test "$4" = /dev/stdin || exit 1
case "$*" in *--no-display-prompt*"-c 2048"*"-ngl 0"*) cat ;; *) exit 2 ;; esac
"#,
    )
    .unwrap();
    fs::set_permissions(&worker, fs::Permissions::from_mode(0o700)).unwrap();
    let content = metadata(512);
    let model = dir.join(format!("{:x}.gguf", Sha256::digest(&content)));
    fs::write(&model, &content).unwrap();
    let invoke = || {
        let mut child = Command::new(env!("CARGO_BIN_EXE_mars-core"))
            .arg("gguf-stdin")
            .arg(&worker)
            .arg(&model)
            .args(["8589934592", "cpu"])
            .env("MARS_SECRET", "sentinel")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        child
            .stdin
            .take()
            .unwrap()
            .write_all(b"private text")
            .unwrap();
        child.wait_with_output().unwrap()
    };
    let response = invoke();
    assert!(response.status.success());
    assert_eq!(response.stdout, b"private text");
    let mut altered = content;
    *altered.last_mut().unwrap() = 1;
    fs::write(&model, altered).unwrap();
    let failed = invoke();
    assert!(!failed.status.success());
    assert!(failed.stdout.is_empty());
    assert!(!String::from_utf8_lossy(&failed.stderr).contains("private text"));
    fs::remove_file(model).unwrap();
    fs::remove_file(worker).unwrap();
    fs::remove_dir(dir).unwrap();
}

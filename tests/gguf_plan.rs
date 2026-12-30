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
    let invoke = |worker: &std::path::Path| {
        let mut child = Command::new(env!("CARGO_BIN_EXE_mars-core"))
            .arg("gguf-stdin")
            .arg(worker)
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
    let oversized = Command::new(env!("CARGO_BIN_EXE_mars-core"))
        .arg("gguf-stdin")
        .arg(&worker)
        .arg(&model)
        .args(["8589934592", "cpu", "1777"])
        .output()
        .unwrap();
    assert!(!oversized.status.success());
    assert!(oversized.stdout.is_empty());
    let response = invoke(&worker);
    assert!(response.status.success());
    assert_eq!(response.stdout, b"private text");
    let completion = dir.join("llama-completion");
    fs::write(
        &completion,
        br#"#!/bin/sh
test -z "$MARS_SECRET" && test "$1" = -m && test "$3" = -f && test "$4" = /dev/stdin || exit 1
case "$*" in *--offline*"--device none --no-kv-offload --no-op-offload"*) cat ;; *) exit 2 ;; esac
"#,
    )
    .unwrap();
    fs::set_permissions(&completion, fs::Permissions::from_mode(0o700)).unwrap();
    let result = invoke(&completion);
    assert!(result.status.success());
    assert_eq!(result.stdout, b"private text");
    let alias = dir.join("unapproved");
    std::os::unix::fs::symlink(&completion, &alias).unwrap();
    assert!(!invoke(&alias).status.success());
    fs::remove_file(alias).unwrap();
    fs::remove_file(completion).unwrap();
    let mut altered = content;
    *altered.last_mut().unwrap() = 1;
    fs::write(&model, altered).unwrap();
    let failed = invoke(&worker);
    assert!(!failed.status.success());
    assert!(failed.stdout.is_empty());
    assert!(!String::from_utf8_lossy(&failed.stderr).contains("private text"));
    fs::remove_file(model).unwrap();
    fs::remove_file(worker).unwrap();
    fs::remove_dir(dir).unwrap();
}

#[cfg(unix)]
#[test]
fn variant_selection_obeys_capacity_shape_and_format() {
    use mars_core::local::select_variant;
    use std::fs;
    let dir = std::env::temp_dir()
        .canonicalize()
        .unwrap()
        .join(format!("mars-select-{}", std::process::id()));
    fs::create_dir(&dir).unwrap();
    let make = |name: &str, kind: u32, width: u32| {
        let path = dir.join(name);
        let mut bytes = metadata(width);
        bytes.truncate(bytes.len() - 128);
        bytes[16..24].copy_from_slice(&7u64.to_le_bytes());
        let key = b"general.file_type";
        bytes.extend((key.len() as u64).to_le_bytes());
        bytes.extend(key);
        bytes.extend(4u32.to_le_bytes());
        bytes.extend(kind.to_le_bytes());
        bytes.extend([0; 128]);
        fs::write(&path, bytes).unwrap();
        path.to_str().unwrap().to_owned()
    };
    let small = make("a.gguf", 15, 512);
    let large = make("b.gguf", 18, 512);
    let unknown = make("c.gguf", 999, 512);
    let mixed = make("d.gguf", 18, 1024);
    let choices = [small.as_str(), large.as_str()];
    assert_eq!(select_variant(&choices, 8 << 30).unwrap().0, 1);
    assert!(select_variant(&choices, 1024).is_err());
    assert!(select_variant(&[&small, &mixed], 8 << 30).is_err());
    assert!(select_variant(&[&unknown, &unknown], 8 << 30).is_err());
    assert!(select_variant(&[small.as_str(); 9], 8 << 30).is_err());
    fs::OpenOptions::new()
        .write(true)
        .open(&large)
        .unwrap()
        .set_len(8 << 20)
        .unwrap();
    // A 6 MiB margin above scratch holds the smaller full context only.
    assert_eq!(
        select_variant(&choices, 2 * ((512 + 6) << 20)).unwrap().0,
        0
    );
    for name in [small, large, unknown, mixed] {
        fs::remove_file(name).unwrap();
    }
    fs::remove_dir(dir).unwrap();
}

#[test]
fn hybrid_requires_the_supported_state_layout_and_memory_budget() {
    fn append(buf: &mut Vec<u8>, s: &str) {
        buf.extend((s.len() as u64).to_le_bytes());
        buf.extend(s.as_bytes());
    }
    let mut data = b"GGUF".to_vec();
    data.extend(3u32.to_le_bytes());
    data.extend(1u64.to_le_bytes());
    data.extend(15u64.to_le_bytes());
    append(&mut data, "general.architecture");
    data.extend(8u32.to_le_bytes());
    append(&mut data, "qwen35");
    for (key, n) in [
        ("general.file_type", 143u32),
        ("qwen35.context_length", 262144),
        ("qwen35.block_count", 32),
        ("qwen35.embedding_length", 4096),
        ("qwen35.attention.head_count", 16),
        ("qwen35.attention.head_count_kv", 4),
        ("qwen35.attention.key_length", 256),
        ("qwen35.attention.value_length", 256),
        ("qwen35.ssm.conv_kernel", 4),
        ("qwen35.ssm.state_size", 128),
        ("qwen35.ssm.group_count", 16),
        ("qwen35.ssm.time_step_rank", 32),
        ("qwen35.ssm.inner_size", 4096),
        ("qwen35.full_attention_interval", 4),
    ] {
        append(&mut data, key);
        data.extend(4u32.to_le_bytes());
        data.extend(n.to_le_bytes());
    }
    let p = plan(&data[..], 2 << 30, 8 << 30).unwrap();
    assert_eq!(p.context, 512);
    assert_eq!(p.estimate, (3 << 30) + (64 << 20));
    assert!(plan(&data[..], 2 << 30, 4 << 30).is_err());
    assert!(plan(&data[..], u64::MAX, 8 << 30).is_err());
    let n = data.len();
    data[n - 4] = 8;
    assert!(plan(&data[..], 2 << 30, 8 << 30).is_err());
}

#[cfg(unix)]
#[test]
fn retry_only_empty_successful_local_completions() {
    use mars_core::local::chat;
    use std::{fs, os::unix::fs::PermissionsExt, sync::atomic::AtomicBool};

    let root = std::env::temp_dir()
        .canonicalize()
        .unwrap()
        .join(format!("mars-local-retry-{}", std::process::id()));
    fs::create_dir(&root).unwrap();
    let model = root.join("test.gguf");
    fs::write(&model, metadata(512)).unwrap();
    let engine = root.join("llama-completion");
    fs::write(
        &engine,
        br#"#!/bin/sh
input=$(cat)
printf . >> "$0.calls"
case "$input" in
  fail) exit 2 ;;
  empty) printf '[end of text]' ;;
  echo) case " $* " in
          *" --temp 0 "*) printf 'A real reply' ;;
          *) printf '%s\n[end of text]' "$input" ;;
        esac ;;
  *) printf 'First reply' ;;
esac
"#,
    )
    .unwrap();
    fs::set_permissions(&engine, fs::Permissions::from_mode(0o700)).unwrap();
    let call = |prompt, cancelled, count| {
        let log = root.join("llama-completion.calls");
        fs::write(&log, "").unwrap();
        let result = chat(
            &engine,
            &model,
            8 << 30,
            prompt,
            &[],
            &AtomicBool::new(cancelled),
        );
        assert_eq!(fs::read(log).unwrap().len(), count);
        result
    };
    assert_eq!(call("normal", false, 1).unwrap(), "First reply");
    assert_eq!(call("echo", false, 2).unwrap(), "A real reply");
    assert!(call("empty", false, 2).is_err());
    assert!(call("fail", false, 1).is_err());
    assert_eq!(
        call("echo", true, 0).unwrap_err().kind(),
        std::io::ErrorKind::Interrupted
    );
    fs::remove_dir_all(root).unwrap();
}

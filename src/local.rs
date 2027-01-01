//! One-shot external llama.cpp worker. Only use a trusted executable and model.
use std::{
    fs::File,
    io::{self, Read},
    path::Path,
    process::{Command, Stdio},
    thread,
    time::{Duration, Instant},
};

pub fn inspect(path: &Path) -> io::Result<u64> {
    let meta = path.metadata()?;
    if !meta.is_file() || meta.len() < 24 {
        return Err(io::ErrorKind::InvalidData.into());
    }
    let mut header = [0; 8];
    File::open(path)?.read_exact(&mut header)?;
    let version = u32::from_le_bytes([header[4], header[5], header[6], header[7]]);
    if &header[..4] != b"GGUF" || !matches!(version, 2 | 3) {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(meta.len())
}
pub fn complete(binary: &Path, model: &Path, prompt: &Path) -> io::Result<()> {
    if !binary.is_absolute()
        || !binary.is_file()
        || !prompt.is_file()
        || prompt.metadata()?.len() > 262144
    {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    inspect(model)?;
    let mut child = Command::new(binary)
        .env_clear()
        .arg("-m")
        .arg(model.canonicalize()?)
        .arg("-f")
        .arg(prompt.canonicalize()?)
        .args(["--single-turn", "-c", "2048", "-n", "256"])
        .stdin(Stdio::null())
        .spawn()?;
    let start = Instant::now();
    loop {
        match child.try_wait() {
            Ok(Some(s)) if s.success() => return Ok(()),
            Ok(Some(_)) => return Err(io::Error::other("Inference worker failed")),
            Ok(None) if start.elapsed() < Duration::from_secs(180) => {
                thread::sleep(Duration::from_millis(100))
            }
            status => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(status
                    .err()
                    .unwrap_or_else(|| io::ErrorKind::TimedOut.into()));
            }
        }
    }
}

mod plan;
pub use plan::{plan, Plan};
pub mod server;

#[cfg(unix)]
pub fn configuration(model: &Path, memory: u64) -> io::Result<Plan> {
    use std::os::unix::fs::OpenOptionsExt;
    let mut file = File::options()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(model)?;
    let meta = file.metadata()?;
    if !model.is_absolute() || !meta.is_file() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let settings = plan(io::BufReader::new(&file), meta.len(), memory)?;
    if let Some(name) = model
        .file_stem()
        .and_then(|s| s.to_str())
        .filter(|s| s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit()))
    {
        let digest =
            crate::download::checksum(&mut file).map_err(|_| io::ErrorKind::InvalidData)?;
        if !digest.eq_ignore_ascii_case(name) {
            return Err(io::ErrorKind::InvalidData.into());
        }
    }
    Ok(settings)
}

/// Replace the helper so cancellation addresses the actual worker, without a shell.
/// Only launch the exact trusted executable selected in this workspace.
/// Some llama-cli builds start a local server, while llama-completion is
/// a separate, in-process interface. Never probe or switch between them.
#[cfg(unix)]
pub fn run_stdin(
    binary: &Path,
    model: &Path,
    memory: u64,
    metal: bool,
    prompt_bytes: Option<u64>,
) -> io::Result<()> {
    use std::os::unix::process::CommandExt;
    Err(worker(binary, model, memory, metal, prompt_bytes)?.exec())
}

#[cfg(unix)]
fn worker(
    binary: &Path,
    model: &Path,
    memory: u64,
    metal: bool,
    prompt_bytes: Option<u64>,
) -> io::Result<Command> {
    if !binary.is_absolute() || (metal && !cfg!(all(target_os = "macos", target_arch = "aarch64")))
    {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let resolved = binary.canonicalize()?;
    let completion = match resolved.file_name().and_then(|value| value.to_str()) {
        Some("llama-completion") => true,
        Some("llama-cli") => false,
        _ => return Err(io::ErrorKind::InvalidInput.into()),
    };
    if !resolved.is_file() || resolved.file_name() != binary.file_name() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let settings = configuration(model, memory)?;
    let hybrid = settings.architecture == "qwen35";
    if hybrid && (!completion || metal) {
        return Err(io::ErrorKind::Unsupported.into());
    }
    let output = if hybrid { 64 } else { 256 };
    // Byte fallback and space for BOS/framing. Legacy raw CLI clients
    // may omit the byte count. The native runner always supplies it.
    if prompt_bytes.is_some_and(|n| n == 0 || n.saturating_add(output + 16) > settings.context) {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let mut worker = Command::new(resolved);
    worker
        .env_clear()
        .arg("-m")
        .arg(model.canonicalize()?)
        .args([
            "-f",
            "/dev/stdin",
            "--single-turn",
            "--no-display-prompt",
            "--no-escape",
            "--no-context-shift",
            "-c",
        ])
        .arg(settings.context.to_string())
        .args([
            "-n",
            if hybrid { "64" } else { "256" },
            "-ngl",
            if metal { "999" } else { "0" },
            "-ctk",
            "f16",
            "-ctv",
            "f16",
        ]);
    if hybrid {
        worker.args(["-t", "3"]);
    }
    if completion {
        worker.args(["--offline", "--simple-io", "--no-warmup", "--fit", "off"]);
        if !metal {
            // Zero GPU layers alone still permits offloading the KV cache
            // and host operations, including on Macs without a Metal queue.
            worker.args(["--device", "none", "--no-kv-offload", "--no-op-offload"]);
        }
    }
    Ok(worker)
}

/// Strip llama.cpp special end-of-turn markers and accidental prompt echoes.
pub fn sanitize_local_reply(raw: &str, prompt: &str) -> String {
    let mut text = raw.trim();
    if !prompt.is_empty() && text.starts_with(prompt) {
        text = text[prompt.len()..].trim();
    }
    for suffix in [
        "[end of text]",
        "<|im_end|>",
        "<|eot_id|>",
        "<|endoftext|>",
        "</s>",
    ] {
        while let Some(stripped) = text.strip_suffix(suffix) {
            text = stripped.trim();
        }
    }
    text.to_owned()
}

/// Format single- or multi-turn prompts cleanly for `llama-completion --single-turn`
/// without duplicating role headers (`User: User:`) across historical turns.
pub fn format_local_prompt(
    prompt: &str,
    history: &[(String, String)],
    context: u64,
    reserve: usize,
) -> String {
    if history.is_empty() {
        return prompt.to_owned();
    }
    let header = "Conversation so far:\n";
    let trailer = "\nReply only to the user's latest message below:\n";
    let base_len = header.len() + trailer.len() + prompt.len();
    let ceiling = (context as usize).saturating_sub(reserve);
    if base_len >= ceiling {
        return prompt.to_owned();
    }
    let mut budget = ceiling - base_len;
    let mut selected = Vec::new();
    for (question, answer) in history.iter().rev() {
        let turn = format!("User: {question}\nAssistant: {answer}\n");
        if turn.len() > budget {
            break;
        }
        budget -= turn.len();
        selected.push(turn);
    }
    if selected.is_empty() {
        return prompt.to_owned();
    }
    selected.reverse();
    let mut text = String::with_capacity(ceiling - budget);
    text.push_str(header);
    for turn in selected {
        text.push_str(&turn);
    }
    text.push_str(trailer);
    text.push_str(prompt);
    text
}

/// Run a cancellable, bounded direct GGUF conversational turn via `llama-completion`
/// when no persistent `llama-server` is running.
#[cfg(unix)]
pub fn chat(
    binary: &Path,
    model: &Path,
    memory: u64,
    prompt: &str,
    history: &[(String, String)],
    cancel: &std::sync::atomic::AtomicBool,
) -> io::Result<String> {
    let plan = configuration(model, memory)?;
    let reserve = if plan.architecture == "qwen35" {
        80
    } else {
        272
    };
    let text = format_local_prompt(prompt, history, plan.context, reserve);
    let mut command = worker(binary, model, memory, false, Some(text.len() as u64))?;
    let started = Instant::now();
    let mut reply = chat_attempt(&mut command, &text, cancel, started)?;
    // Some small models echo the prompt and immediately stop. Only retry a
    // successful, empty local completion, within the original turn deadline.
    if reply.is_empty() && binary.file_name() == Some("llama-completion".as_ref()) {
        command.args(["--temp", "0"]);
        reply = chat_attempt(&mut command, &text, cancel, started)?;
    }
    if reply.is_empty() {
        return Err(io::Error::other("No local response"));
    }
    Ok(reply)
}

#[cfg(not(unix))]
pub fn chat(
    binary: &Path,
    model: &Path,
    _memory: u64,
    _prompt: &str,
    _history: &[(String, String)],
    _cancel: &std::sync::atomic::AtomicBool,
) -> io::Result<String> {
    if !binary.is_absolute() || !model.is_absolute() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    Err(io::Error::other(
        "Direct CLI local inference uses persistent llama-server on Windows.",
    ))
}

#[cfg(unix)]
fn chat_attempt(
    command: &mut Command,
    text: &str,
    cancel: &std::sync::atomic::AtomicBool,
    started: Instant,
) -> io::Result<String> {
    use std::io::Write;
    let interrupted = || {
        cancel.load(std::sync::atomic::Ordering::Acquire)
            || started.elapsed() >= Duration::from_secs(180)
    };
    if interrupted() {
        return Err(io::ErrorKind::Interrupted.into());
    }
    let mut child = command
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()?;
    let pipe = child
        .stdout
        .take()
        .ok_or_else(|| io::Error::other("Local stdout unavailable"))?;
    let reader = thread::spawn(move || {
        let mut data = Vec::new();
        pipe.take(1_048_577).read_to_end(&mut data)?;
        Ok::<_, io::Error>(data)
    });
    let mut stdin = child
        .stdin
        .take()
        .ok_or_else(|| io::Error::other("Local stdin unavailable"))?;
    let payload = text.as_bytes().to_vec();
    let writer = thread::spawn(move || {
        let res = stdin.write_all(&payload);
        drop(stdin);
        res
    });
    while child.try_wait()?.is_none() {
        if interrupted() {
            let _ = child.kill();
            let _ = child.wait();
            let _ = writer.join();
            let _ = reader.join();
            return Err(io::ErrorKind::Interrupted.into());
        }
        thread::sleep(Duration::from_millis(25));
    }
    let result = child.wait()?;
    let write_res = writer.join();
    let data = reader
        .join()
        .map_err(|_| io::Error::other("Local output interrupted"))??;
    if data.len() > 1_048_576 {
        return Err(io::ErrorKind::InvalidData.into());
    }
    if interrupted() {
        return Err(io::ErrorKind::Interrupted.into());
    }
    if !result.success() {
        return Err(io::Error::other("Local worker failed"));
    }
    if let Ok(Err(err)) = write_res {
        if err.kind() != io::ErrorKind::BrokenPipe {
            return Err(err);
        }
    }
    Ok(sanitize_local_reply(&String::from_utf8_lossy(&data), text))
}

/// Compare user-selected quantizations of the same model. Numeric codes match
/// llama_ftype in llama.cpp b5401. These preferences are not quality scores.
#[cfg(unix)]
pub fn select_variant(files: &[&str], memory: u64) -> io::Result<(usize, Plan, &'static str)> {
    if !(2..=8).contains(&files.len()) {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let mut best: Option<(usize, Plan, &'static str)> = None;
    let mut best_score = (0, 0, 0);
    for (index, file) in files.iter().enumerate() {
        let candidate = match configuration(Path::new(file), memory) {
            Ok(v) => v,
            Err(e) if e.kind() == io::ErrorKind::OutOfMemory => continue,
            Err(e) => return Err(e),
        };
        let (priority, label) = match candidate.file_type {
            Some(7) => (8, "Q8_0"),
            Some(18) => (7, "Q6_K"),
            Some(17) => (6, "Q5_K_M"),
            Some(16) => (5, "Q5_K_S"),
            Some(15) => (4, "Q4_K_M"),
            Some(14) => (3, "Q4_K_S"),
            Some(2) => (2, "Q4_0"),
            Some(12) => (1, "Q3_K_M"),
            _ => continue,
        };
        if let Some((_, previous, _)) = &best {
            if previous.architecture != candidate.architecture || previous.shape != candidate.shape
            {
                return Err(io::ErrorKind::InvalidInput.into());
            }
        }
        let score = (candidate.context, priority, u64::MAX - candidate.estimate);
        if score > best_score {
            best_score = score;
            best = Some((index, candidate, label));
        }
    }
    best.ok_or_else(|| io::ErrorKind::Unsupported.into())
}

#[cfg(unix)]
mod catalog;
#[cfg(unix)]
pub use catalog::catalog;

/// As for llama-cli, exec replaces this helper; cancellation addresses the
/// inference PID itself. No interpreter discovery through PATH or shell.
#[cfg(unix)]
pub fn mlx_stdin(python: &Path, folder: &Path) -> io::Result<()> {
    use std::os::unix::process::CommandExt;
    if !cfg!(all(target_os = "macos", target_arch = "aarch64"))
        || !python.is_absolute()
        || !python.is_file()
        || !matches!(
            python.file_name().and_then(|n| n.to_str()),
            Some("python" | "python3")
        )
        || !folder.is_absolute()
        || !folder.is_dir()
        || folder.canonicalize()? != folder
    {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    Err(Command::new(python)
        .env_clear()
        .current_dir("/")
        .env("HF_HUB_OFFLINE", "1")
        .env("TRANSFORMERS_OFFLINE", "1")
        .env("HF_HUB_DISABLE_TELEMETRY", "1")
        .env("HF_HUB_DISABLE_IMPLICIT_TOKEN", "1")
        .env("TOKENIZERS_PARALLELISM", "false")
        .env("HF_HOME", "/dev/null")
        .args(["-I", "-B", "-c", include_str!("local/mlx_worker.py")])
        .arg(folder)
        .exec())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn format_local_prompt_preserves_single_turn_and_chronological_history() {
        assert_eq!(format_local_prompt("Hi", &[], 2048, 272), "Hi");

        let history = vec![
            ("My name is Bunny.".to_owned(), "Hello Bunny!".to_owned()),
            ("I write Rust.".to_owned(), "Rust is great.".to_owned()),
        ];
        let formatted = format_local_prompt("What is my name?", &history, 2048, 272);
        assert!(!formatted.contains("User: User:"));
        let first_idx = formatted.find("User: My name is Bunny.").unwrap();
        let second_idx = formatted.find("User: I write Rust.").unwrap();
        let prompt_idx = formatted.find("What is my name?").unwrap();
        assert!(first_idx < second_idx && second_idx < prompt_idx);

        // Tight context falls back cleanly to latest turns or bare prompt.
        let tight = format_local_prompt("What is my name?", &history, 340, 272);
        assert_eq!(tight, "What is my name?");
    }
}

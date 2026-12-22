use mars_core::{provider::Endpoint, store::Store};
use std::{
    env,
    io::{self, Read, Write},
    sync::atomic::AtomicBool,
};
fn input() -> Result<String, String> {
    let mut s = String::new();
    io::stdin()
        .take(262145)
        .read_to_string(&mut s)
        .map_err(|_| "UTF-8 input required")?;
    if s.len() > 262144 || s.trim().is_empty() {
        return Err("Expected 1–262144 bytes".into());
    }
    Ok(s)
}
fn run() -> Result<(), String> {
    let args: Vec<String> = env::args().skip(1).collect();
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args.as_slice() {
        ["gguf", binary, model, prompt] => {
            mars_core::local::complete(binary.as_ref(), model.as_ref(), prompt.as_ref())
                .map_err(|e| e.to_string())?
        }
        ["ask", provider, model] => {
            let endpoint =
                Endpoint::named(provider, model).map_err(|_| "Invalid provider or model")?;
            let key = if *provider == "local" {
                String::new()
            } else {
                env::var(format!("MARS_{}_KEY", provider.to_ascii_uppercase()))
                    .map_err(|_| "Missing provider-specific key")?
            };
            let cancel = AtomicBool::new(false);
            let mut out = io::stdout().lock();
            endpoint
                .stream(model, &key, &input()?, &cancel, |s| {
                    let safe: String = s
                        .chars()
                        .filter(|c| !c.is_control() || matches!(c, '\n' | '\t'))
                        .collect();
                    if out
                        .write_all(safe.as_bytes())
                        .and_then(|_| out.flush())
                        .is_err()
                    {
                        cancel.store(true, std::sync::atomic::Ordering::Release)
                    }
                })
                .map_err(|e| format!("Request failed: {e:?}"))?;
            writeln!(out).map_err(|e| e.to_string())?;
        }
        ["preview", root, file] => println!(
            "{}",
            serde_json::json!(mars_core::policy::preview(root.as_ref(), file.as_ref())
                .map_err(|e| e.to_string())?)
        ),
        ["db", path, p, op, rest @ ..] => {
            let mut db = Store::open(path).map_err(|e| e.to_string())?;
            let result = match (*op, rest) {
                ("create", [s]) => db.create(p, s, s).map(|_| serde_json::json!(true)),
                ("append", [s, role]) => db
                    .append(p, s, role, &input()?)
                    .map(|id| serde_json::json!(id)),
                ("history", [s]) => db.page(p, s, i64::MAX).map(|v| serde_json::json!(v)),
                ("find", [term]) => db.search(p, term).map(|v| serde_json::json!(v)),
                ("remember", [key]) => db
                    .remember(p, key, input()?.trim(), "manual", None)
                    .map(|_| serde_json::json!(true)),
                ("recall", [key]) => db
                    .recall(
                        p,
                        key,
                        std::time::SystemTime::now()
                            .duration_since(std::time::UNIX_EPOCH)
                            .map_err(|_| "Clock error")?
                            .as_secs() as i64,
                    )
                    .map(|v| serde_json::json!(v)),
                ("forget", [key]) => db.forget(p, key).map(|v| serde_json::json!(v)),
                ("import", [title]) => db
                    .document(p, title, &input()?)
                    .map(|v| serde_json::json!(v)),
                ("cite", [term]) => db.excerpts(p, term).map(|v| serde_json::json!(v)),
                _ => return Err("Unknown db operation or arguments".into()),
            }
            .map_err(|e| e.to_string())?;
            println!("{result}");
        }
        _ => {
            return Err(
                "Usage: mars-core ask PROVIDER MODEL | preview ROOT FILE | db PATH PROJECT OP ARGS"
                    .into(),
            )
        }
    }
    Ok(())
}
fn main() {
    if let Err(e) = run() {
        eprintln!("{e}");
        std::process::exit(1)
    }
}

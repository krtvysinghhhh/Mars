//! Manual probe only. Read one selected key from the macOS driver over stdin.
use mars_core::{
    context::Limits,
    provider::{provider_manifest, Content, Endpoint, Error},
};
use std::{
    io::Read,
    sync::atomic::{AtomicBool, Ordering},
    time::Instant,
};
use zeroize::Zeroizing;

fn run() -> Result<(), Error> {
    let args = std::env::args().skip(1).collect::<Vec<_>>();
    let [provider, model, mode] = args.as_slice() else {
        return Err(Error::Invalid);
    };
    if !provider_manifest()
        .as_array()
        .unwrap()
        .iter()
        .any(|p| p["id"] == provider.as_str())
        || !matches!(mode.as_str(), "catalog" | "two-requests" | "three-requests")
    {
        return Err(Error::Invalid);
    }
    let endpoint = Endpoint::named(provider, model)?.with_limits(Some(Limits {
        output: Some(64),
        ..Limits::default()
    }));
    let mut key = Zeroizing::new(String::new());
    std::io::stdin()
        .take(8193)
        .read_to_string(&mut key)
        .map_err(|_| Error::Invalid)?;
    if key.is_empty() || key.len() > 8192 || !key.bytes().all(|b| b.is_ascii_graphic()) {
        return Err(Error::Invalid);
    }
    let models = if provider == "opencode" {
        Endpoint::public_opencode_ids()?
    } else {
        endpoint.models(&key)?
    };
    let present = models.contains(model);
    println!(
        "route={provider} catalog_count={} selected_model_present={present}",
        models.len()
    );
    if mode == "catalog" {
        return Ok(());
    }
    if !present {
        return Err(Error::Invalid);
    }
    let cancel = AtomicBool::new(false);
    let first = "Reply with just the word Saturn.";
    let answer = endpoint.complete(
        model,
        &key,
        Content {
            prompt: first,
            history: &[],
            images: &[],
        },
        &cancel,
    )?;
    if !answer.trim().eq_ignore_ascii_case("Saturn") {
        return Err(Error::Protocol);
    }
    println!("standard=PASS");
    let mut response = String::new();
    let start = Instant::now();
    let mut first_delta = None;
    endpoint.stream_with_history(
        model,
        &key,
        "Repeat your previous word exactly.",
        &[(first.into(), answer)],
        &cancel,
        |text| {
            if !text.is_empty() {
                first_delta.get_or_insert(start.elapsed());
            }
            if response.len() + text.len() > 4096 {
                cancel.store(true, Ordering::Release);
            } else {
                response.push_str(text);
            }
        },
    )?;
    if !response.trim().eq_ignore_ascii_case("Saturn") {
        return Err(Error::Protocol);
    }
    println!(
        "stream_history=PASS first_delta_ms={}",
        first_delta.ok_or(Error::Empty)?.as_millis()
    );
    if mode == "three-requests" {
        let mut stop = None;
        let result = endpoint.stream(
            model,
            &key,
            "Count from 1 to 40 in words.",
            &cancel,
            |delta| {
                if !delta.is_empty() {
                    stop.get_or_insert(Instant::now());
                    cancel.store(true, Ordering::Release);
                }
            },
        );
        if result != Err(Error::Cancelled) {
            return Err(Error::Protocol);
        }
        println!(
            "cancel=PASS local_latency_ms={}",
            stop.ok_or(Error::Empty)?.elapsed().as_millis()
        );
    }
    Ok(())
}
fn main() {
    if let Err(error) = run() {
        eprintln!("Verification stopped. {}", error.describe());
        std::process::exit(1);
    }
}

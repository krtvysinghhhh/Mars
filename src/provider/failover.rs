//! Pre-stream credential rotation and bounded model failover.
//!
//! Keys are bound strictly to their owning provider destination and zeroized on drop.
//! Rotation or failover ONLY happens before any stream delta has been emitted,
//! preventing duplicate or stitched partial responses.

use super::{Endpoint, Error};
use zeroize::Zeroizing;

pub const MAX_KEY_RING: usize = 8;
pub const MAX_FALLBACK_TARGETS: usize = 4;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FailoverReason {
    Auth,
    Quota,
    RateLimit,
    Overloaded,
    Unavailable,
    NonRetryable,
}

pub fn classify(error: &Error) -> FailoverReason {
    match error {
        Error::Http(401 | 403, _) => FailoverReason::Auth,
        Error::Quota | Error::Http(402, _) => FailoverReason::Quota,
        Error::Http(429, _) => FailoverReason::RateLimit,
        Error::Http(529 | 503, _) => FailoverReason::Overloaded,
        Error::Http(code, _) if *code >= 500 => FailoverReason::Unavailable,
        Error::Connect | Error::Timeout => FailoverReason::Unavailable,
        _ => FailoverReason::NonRetryable,
    }
}

/// Whether trying another API key for the *same* provider can resolve `error`.
pub fn should_rotate_key(error: &Error) -> bool {
    matches!(
        classify(error),
        FailoverReason::Auth | FailoverReason::Quota | FailoverReason::RateLimit
    )
}

/// Whether falling over to another model/route after exhausting the primary can resolve `error`.
pub fn should_failover_model(error: &Error) -> bool {
    matches!(
        classify(error),
        FailoverReason::Quota
            | FailoverReason::RateLimit
            | FailoverReason::Overloaded
            | FailoverReason::Unavailable
    )
}

/// Ordered ring of 1..=8 API keys belonging to a single provider destination.
#[derive(Debug)]
pub struct KeyRing {
    keys: Vec<Zeroizing<String>>,
}

impl KeyRing {
    pub fn single(key: Zeroizing<String>) -> Self {
        Self { keys: vec![key] }
    }

    pub fn from_keys(keys: Vec<Zeroizing<String>>) -> Result<Self, Error> {
        if keys.is_empty() || keys.len() > MAX_KEY_RING {
            return Err(Error::Invalid);
        }
        Ok(Self { keys })
    }

    pub fn len(&self) -> usize {
        self.keys.len()
    }

    pub fn is_empty(&self) -> bool {
        self.keys.is_empty()
    }

    pub fn iter(&self) -> impl Iterator<Item = &str> {
        self.keys.iter().map(|k| k.as_str())
    }
}

/// Run a pre-stream operation across all keys in `ring`, rotating only when
/// `should_rotate_key(&err)` is true and `has_emitted()` is still false.
pub fn run_with_key_ring<T>(
    ring: &KeyRing,
    mut has_emitted: impl FnMut() -> bool,
    mut attempt: impl FnMut(&str) -> Result<T, Error>,
) -> Result<(T, usize), Error> {
    let mut last_err = Error::Invalid;
    for (index, key) in ring.iter().enumerate() {
        match attempt(key) {
            Ok(value) => return Ok((value, index)),
            Err(err) => {
                let can_rotate =
                    index + 1 < ring.len() && !has_emitted() && should_rotate_key(&err);
                last_err = err;
                if !can_rotate {
                    return Err(last_err);
                }
            }
        }
    }
    Err(last_err)
}

/// A validated fallback model on the same provider (or local server).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FallbackTarget {
    pub provider: String,
    pub model: String,
}

/// Parse a comma-separated list of fallback models for the same provider.
/// Format: `model1,model2` (max 4 entries). Each entry is validated against
/// `Endpoint::named(provider, model)` before any network traffic occurs.
pub fn parse_same_provider_fallbacks(
    provider: &str,
    raw: &str,
) -> Result<Vec<FallbackTarget>, Error> {
    let mut targets = Vec::new();
    for part in raw.split(',') {
        let model = part.trim();
        if model.is_empty() {
            continue;
        }
        if targets.len() >= MAX_FALLBACK_TARGETS {
            return Err(Error::Invalid);
        }
        Endpoint::named(provider, model)?;
        if !targets.iter().any(|t: &FallbackTarget| t.model == model) {
            targets.push(FallbackTarget {
                provider: provider.to_owned(),
                model: model.to_owned(),
            });
        }
    }
    Ok(targets)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn key_ring_rotates_on_auth_and_rate_limit_only_before_emission() {
        let ring = KeyRing::from_keys(vec![
            Zeroizing::new("k1".into()),
            Zeroizing::new("k2".into()),
            Zeroizing::new("k3".into()),
        ])
        .unwrap();
        let mut seen = Vec::new();
        let (val, idx) = run_with_key_ring(
            &ring,
            || false,
            |k| {
                seen.push(k.to_owned());
                if k == "k1" {
                    Err(Error::Http(401, None))
                } else if k == "k2" {
                    Err(Error::Http(429, Some("10".into())))
                } else {
                    Ok("ok")
                }
            },
        )
        .unwrap();
        assert_eq!(val, "ok");
        assert_eq!(idx, 2);
        assert_eq!(seen, vec!["k1", "k2", "k3"]);

        // Once output has been emitted, rotation must stop immediately.
        let calls = std::cell::Cell::new(0usize);
        let err = run_with_key_ring(
            &ring,
            || calls.get() > 0,
            |_| {
                calls.set(calls.get() + 1);
                Err::<(), _>(Error::Http(429, None))
            },
        )
        .unwrap_err();
        assert_eq!(err, Error::Http(429, None));
        assert_eq!(calls.get(), 1);

        // Non-retryable errors (400/ContextOverflow) never rotate keys.
        let mut bad_calls = 0usize;
        let err = run_with_key_ring(
            &ring,
            || false,
            |_| {
                bad_calls += 1;
                Err::<(), _>(Error::ContextOverflow)
            },
        )
        .unwrap_err();
        assert_eq!(err, Error::ContextOverflow);
        assert_eq!(bad_calls, 1);
    }

    #[test]
    fn same_provider_fallbacks_validate_and_deduplicate() {
        let list =
            parse_same_provider_fallbacks("openai", "gpt-4.1-mini, gpt-4o-mini, gpt-4.1-mini")
                .unwrap();
        assert_eq!(list.len(), 2);
        assert_eq!(list[0].model, "gpt-4.1-mini");
        assert_eq!(list[1].model, "gpt-4o-mini");

        // Rejects invalid model IDs (e.g. path traversal) and >4 entries.
        assert_eq!(
            parse_same_provider_fallbacks("openai", "../bad"),
            Err(Error::Invalid)
        );
        assert_eq!(
            parse_same_provider_fallbacks("openai", "a,b,c,d,e"),
            Err(Error::Invalid)
        );
    }
}

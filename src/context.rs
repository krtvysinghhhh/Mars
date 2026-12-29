//! Explicit model limits and conservative, byte-based context budgeting.
//!
//! Token numbers here are *estimates* derived from UTF-8 byte length, not
//! tokenizer counts. They are never reported as provider usage.
pub mod compaction;
use serde_json::Value;

pub const ESTIMATE_BYTES_PER_TOKEN: usize = 4;
pub const DEFAULT_HISTORY_BYTES: usize = 65536;
pub const MAX_HISTORY_BYTES: usize = 262144;
pub const MAX_HISTORY_PAIRS: usize = 64;
pub const DEFAULT_OUTPUT_RESERVE: u64 = 2048;

/// Capabilities and limits explicitly advertised for the selected model.
/// Absent fields stay unknown; unknown support is never treated as a yes.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Limits {
    pub context: Option<u64>,
    pub input: Option<u64>,
    pub margin: Option<u64>,
    pub pdf: Option<bool>,
    pub text_input: Option<bool>,
    pub text_output: Option<bool>,
    pub audio_input: Option<bool>,
    pub audio_output: Option<bool>,
    pub streaming: Option<bool>,
    pub summarize: Option<bool>,

    pub output: Option<u64>,
    pub image: Option<bool>,
    pub file: Option<bool>,
    pub tools: Option<bool>,
    pub structured: Option<bool>,
    pub reasoning: Option<bool>,
}

impl Limits {
    /// Parse the compact native `--limits=` object. Unknown keys and wrong
    /// types are rejected rather than ignored.
    pub fn parse(json: &str) -> Result<Self, &'static str> {
        if json.len() > 2048 {
            return Err("Limits too large");
        }
        let value: Value = serde_json::from_str(json).map_err(|_| "Invalid limits")?;
        let object = value.as_object().ok_or("Invalid limits")?;
        let mut limits = Limits::default();
        for (key, value) in object {
            match key.as_str() {
                "context" => limits.context = Some(size(value)?),
                "input" => limits.input = Some(size(value)?),
                "margin" => {
                    limits.margin = Some(
                        value
                            .as_u64()
                            .filter(|n| *n <= 25)
                            .ok_or("Invalid margin")?,
                    )
                }
                "pdf" => limits.pdf = Some(flag(value)?),
                "text_input" => limits.text_input = Some(flag(value)?),
                "text_output" => limits.text_output = Some(flag(value)?),
                "audio_input" => limits.audio_input = Some(flag(value)?),
                "audio_output" => limits.audio_output = Some(flag(value)?),
                "streaming" => limits.streaming = Some(flag(value)?),
                "summarize" => limits.summarize = Some(flag(value)?),

                "output" => limits.output = Some(size(value)?),
                "image" => limits.image = Some(flag(value)?),
                "file" => limits.file = Some(flag(value)?),
                "tools" => limits.tools = Some(flag(value)?),
                "structured" => limits.structured = Some(flag(value)?),
                "reasoning" => limits.reasoning = Some(flag(value)?),
                _ => return Err("Unknown limit"),
            }
        }
        Ok(limits)
    }

    /// Reserved output tokens. An unknown output limit reserves at most half
    /// the context window so a small advertised window remains usable.
    pub fn output_reserve(&self) -> u64 {
        match (self.context, self.output) {
            (Some(context), Some(output)) => output.min(context),
            (Some(context), None) => DEFAULT_OUTPUT_RESERVE.min(context / 2).max(1).min(context),
            (None, Some(output)) => output,
            (None, None) => DEFAULT_OUTPUT_RESERVE,
        }
    }

    /// Input byte ceiling derived from the advertised context window minus
    /// reserved output. `None` means the limit is unknown.
    pub fn input_byte_limit(&self) -> Option<usize> {
        let tokens = self.input_tokens()?.saturating_sub(self.safety_tokens());
        // The native planner uses a conservative UTF-8 byte ceiling in
        // addition to the old byte/4 display estimate. Legacy envelopes
        // retain their original planning rules.
        let multiplier = if self.margin.is_some() {
            1
        } else {
            ESTIMATE_BYTES_PER_TOKEN
        };
        usize::try_from(tokens.saturating_mul(multiplier as u64)).ok()
    }

    fn input_tokens(&self) -> Option<u64> {
        let shared = self
            .context
            .map(|n| n.saturating_sub(self.output_reserve()));
        match (shared, self.input) {
            (Some(a), Some(b)) => Some(a.min(b)),
            (a, b) => a.or(b),
        }
    }

    pub fn safety_tokens(&self) -> u64 {
        self.input_tokens()
            .unwrap_or(0)
            .saturating_mul(self.margin.unwrap_or(0))
            .div_ceil(100)
    }

    pub fn supports_text(&self, stream: bool) -> bool {
        self.text_input != Some(false)
            && self.text_output != Some(false)
            && (!stream || self.streaming != Some(false))
    }

    pub fn permits_image(&self) -> bool {
        self.image == Some(true)
    }

    pub fn permits_tools(&self) -> bool {
        self.tools == Some(true)
    }

    /// Serialize only explicitly advertised fields so later resumption keeps
    /// the same fail-closed capability set.
    pub fn to_json(&self) -> String {
        let mut object = serde_json::Map::new();
        if let Some(value) = self.context {
            object.insert("context".into(), value.into());
        }
        if let Some(value) = self.output {
            object.insert("output".into(), value.into());
        }
        if let Some(value) = self.input {
            object.insert("input".into(), value.into());
        }
        if let Some(value) = self.margin {
            object.insert("margin".into(), value.into());
        }
        for (name, value) in [
            ("pdf", self.pdf),
            ("text_input", self.text_input),
            ("text_output", self.text_output),
            ("audio_input", self.audio_input),
            ("audio_output", self.audio_output),
            ("streaming", self.streaming),
            ("summarize", self.summarize),
            ("image", self.image),
            ("file", self.file),
            ("tools", self.tools),
            ("structured", self.structured),
            ("reasoning", self.reasoning),
        ] {
            if let Some(value) = value {
                object.insert(name.into(), value.into());
            }
        }
        Value::Object(object).to_string()
    }
}

fn size(value: &Value) -> Result<u64, &'static str> {
    value
        .as_u64()
        .filter(|n| (1..=1_000_000_000).contains(n))
        .ok_or("Invalid limit value")
}

fn flag(value: &Value) -> Result<bool, &'static str> {
    value.as_bool().ok_or("Invalid capability value")
}

/// Estimate tokens from UTF-8 bytes. Always labelled an estimate by callers.
pub fn estimate_tokens(bytes: usize) -> u64 {
    bytes.div_ceil(ESTIMATE_BYTES_PER_TOKEN) as u64
}

/// Result of fitting history into an explicit budget. Counts are estimates.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    pub input_bytes: usize,
    pub media_tokens: u64,
    pub safety_tokens: u64,
    pub accounting_tokens: u64,
    pub summary_pairs: usize,
    pub input_tokens_estimate: u64,
    pub limit_tokens: Option<u64>,
    pub output_reserved: u64,
    pub history_bytes: usize,
    pub history_pairs: usize,
    pub dropped_pairs: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BudgetError {
    ContextOverflow,
}

pub type Exchange = (String, String);

/// Choose the newest complete history pairs that fit. The current prompt and
/// any system/tool bytes are always kept; overflow is an explicit error, never
/// silent truncation of the current request.
pub fn plan_history<'a>(
    history: &'a [Exchange],
    prompt_and_system_bytes: usize,
    tool_schema_bytes: usize,
    limits: Option<&Limits>,
) -> Result<(Vec<&'a Exchange>, Plan), BudgetError> {
    plan_with_media(
        history,
        prompt_and_system_bytes,
        tool_schema_bytes,
        0,
        limits,
    )
}

pub fn plan_with_media<'a>(
    history: &'a [Exchange],
    prompt_and_system_bytes: usize,
    tool_schema_bytes: usize,
    media_tokens: u64,
    limits: Option<&Limits>,
) -> Result<(Vec<&'a Exchange>, Plan), BudgetError> {
    let strict = limits.is_some_and(|value| value.margin.is_some());
    let role_tokens = if strict { 12 } else { 0 };
    let explicit_limit = limits
        .and_then(Limits::input_byte_limit)
        .map(|cap| {
            let multiplier = if strict { 1 } else { ESTIMATE_BYTES_PER_TOKEN };
            let cost = usize::try_from(media_tokens)
                .unwrap_or(usize::MAX)
                .saturating_mul(multiplier);
            cap.checked_sub(cost)
                .and_then(|n| n.checked_sub(role_tokens))
                .ok_or(BudgetError::ContextOverflow)
        })
        .transpose()?;
    let fixed = prompt_and_system_bytes.saturating_add(tool_schema_bytes);
    let history_budget = match explicit_limit {
        Some(limit) => {
            if fixed > limit {
                return Err(BudgetError::ContextOverflow);
            }
            (limit - fixed).min(MAX_HISTORY_BYTES)
        }
        None => DEFAULT_HISTORY_BYTES,
    };
    let mut used = 0usize;
    let mut selected = Vec::new();
    for pair in history.iter().rev() {
        if selected.len() >= MAX_HISTORY_PAIRS {
            break;
        }
        let size = pair.0.len().saturating_add(pair.1.len());
        let overhead: usize = 2 * role_tokens * (selected.len() + 1);
        if size.saturating_add(overhead) > history_budget - used {
            break;
        }
        used += size;
        selected.push(pair);
    }
    selected.reverse();
    let pairs = selected.len();
    let dropped_pairs = history.len() - pairs;
    let input_bytes = fixed.saturating_add(used);
    Ok((
        selected,
        Plan {
            input_bytes,
            media_tokens,
            safety_tokens: limits.map(Limits::safety_tokens).unwrap_or(0),
            accounting_tokens: media_tokens
                .saturating_add(if strict {
                    input_bytes as u64
                } else {
                    estimate_tokens(input_bytes)
                })
                .saturating_add((role_tokens * (1 + 2 * pairs)) as u64),
            summary_pairs: 0,
            input_tokens_estimate: estimate_tokens(input_bytes),
            limit_tokens: limits.and_then(|l| l.context.or(l.input)),
            output_reserved: limits.map(Limits::output_reserve).unwrap_or(0),
            history_bytes: used,
            history_pairs: pairs,
            dropped_pairs,
        },
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pair(user: &str, reply: &str) -> Exchange {
        (user.into(), reply.into())
    }

    #[test]
    fn limits_parse_only_known_bounded_fields() {
        let parsed =
            Limits::parse(r#"{"context":32000,"output":1024,"image":true,"tools":false}"#).unwrap();
        assert_eq!(parsed.context, Some(32000));
        assert_eq!(parsed.output, Some(1024));
        assert_eq!(parsed.image, Some(true));
        assert_eq!(parsed.tools, Some(false));
        assert_eq!(parsed.reasoning, None);
        assert!(parsed.permits_image());
        for bad in [
            "[]",
            "{} trailing",
            r#"{"context":0}"#,
            r#"{"context":-1}"#,
            r#"{"context":"4096"}"#,
            r#"{"image":"yes"}"#,
            r#"{"system":true}"#,
            r#"{"context":1.5}"#,
            r#"{"context":4294967296}"#,
        ] {
            assert!(Limits::parse(bad).is_err(), "{bad}");
        }
        assert!(Limits::parse(&format!("{{\"context\":{}}}", "1".repeat(2100))).is_err());
    }

    #[test]
    fn estimates_are_byte_based_and_documented_as_estimates() {
        assert_eq!(estimate_tokens(0), 0);
        assert_eq!(estimate_tokens(1), 1);
        assert_eq!(estimate_tokens(4), 1);
        assert_eq!(estimate_tokens(5), 2);
        assert_eq!(estimate_tokens(16), 4);
        assert_eq!(ESTIMATE_BYTES_PER_TOKEN, 4);
    }

    #[test]
    fn history_is_selected_newest_first_without_splitting_pairs() {
        let history = vec![pair("one", "1"), pair("two", "22"), pair("three", "333")];
        // 8 context tokens - 4 reserved = 16 input bytes; prompt 2 bytes leaves
        // 14 for history: exactly the newest two pairs (5 + 8), not the oldest.
        let limits = Limits {
            context: Some(8),
            output: Some(4),
            ..Limits::default()
        };
        let prompt = 2; // bytes
        let (chosen, plan) = plan_history(&history, prompt, 0, Some(&limits)).unwrap();
        assert_eq!(chosen.len(), 2);
        assert_eq!(chosen[0].0, "two");
        assert_eq!(chosen[1].0, "three");
        assert_eq!(plan.dropped_pairs, 1);
        assert_eq!(plan.history_pairs, 2);
        assert_eq!(plan.limit_tokens, Some(8));
        assert_eq!(plan.output_reserved, 4);
        assert!(plan.input_bytes <= limits.input_byte_limit().unwrap());
        assert_eq!(
            plan.input_tokens_estimate,
            estimate_tokens(plan.input_bytes)
        );
    }

    #[test]
    fn dropping_an_oversized_pair_keeps_order_and_never_splits() {
        let history = vec![
            pair("old", "reply"),
            pair("big", &"x".repeat(64)),
            pair("new", "ok"),
        ];
        let limits = Limits {
            context: Some(16),
            output: Some(8),
            ..Limits::default()
        };
        // input budget = 32 bytes, prompt = 1 byte, only "new"/"ok" fits.
        let (chosen, plan) = plan_history(&history, 1, 0, Some(&limits)).unwrap();
        assert_eq!(chosen.len(), 1);
        assert_eq!(chosen[0].0, "new");
        assert_eq!(plan.dropped_pairs, 2);
    }

    #[test]
    fn prompt_that_cannot_fit_is_an_explicit_overflow() {
        let limits = Limits {
            context: Some(4),
            output: Some(2),
            ..Limits::default()
        };
        // 8 input bytes available; a 9-byte prompt overflows.
        assert_eq!(
            plan_history(&[], 9, 0, Some(&limits)).unwrap_err(),
            BudgetError::ContextOverflow
        );
        // Tool schema bytes count against the same input budget.
        assert_eq!(
            plan_history(&[], 5, 4, Some(&limits)).unwrap_err(),
            BudgetError::ContextOverflow
        );
        // Output reserve is clamped to the context window.
        let odd = Limits {
            context: Some(4),
            output: Some(99),
            ..Limits::default()
        };
        assert!(plan_history(&[], 1, 0, Some(&odd)).is_err());
    }

    #[test]
    fn absent_output_limit_never_consumes_the_whole_context_window() {
        let unknown_output = Limits {
            context: Some(1024),
            ..Limits::default()
        };
        assert_eq!(unknown_output.output_reserve(), 512);
        assert_eq!(unknown_output.input_byte_limit(), Some(2048));
        let large = Limits {
            context: Some(32_000),
            ..Limits::default()
        };
        assert_eq!(large.output_reserve(), DEFAULT_OUTPUT_RESERVE);
        let explicit = Limits {
            context: Some(64),
            output: Some(100),
            ..Limits::default()
        };
        assert_eq!(explicit.output_reserve(), 64);
        let tiny = Limits {
            context: Some(1),
            ..Limits::default()
        };
        assert_eq!(tiny.output_reserve(), 1);
        assert_eq!(tiny.input_byte_limit(), Some(0));
    }

    #[test]
    fn missing_limits_keep_the_bounded_default_and_schema_accounting() {
        let history: Vec<_> = (0..48)
            .map(|i| pair(&format!("user-{i}"), &format!("reply-{i}")))
            .collect();
        let (chosen, plan) = plan_history(&history, 10, 0, None).unwrap();
        assert_eq!(chosen.len(), 48);
        assert_eq!(plan.dropped_pairs, 0);
        assert_eq!(plan.limit_tokens, None);
        assert!(plan.history_bytes <= DEFAULT_HISTORY_BYTES);
        // Explicit metadata does not force support for absent fields.
        let unknown = Limits::parse("{}").unwrap();
        assert!(!unknown.permits_image());
        assert!(unknown.context.is_none());
    }
}

#[test]
fn native_window_includes_separate_input_ceiling_margin_roles_and_media() {
    let limits = Limits::parse(r#"{"context":1000,"input":500,"output":300,"margin":10,"image":true,"audio_output":false,"streaming":true}"#).unwrap();
    assert_eq!(Limits::parse(&limits.to_json()).unwrap(), limits);
    assert_eq!(limits.input_byte_limit(), Some(450));
    assert!(Limits::parse(r#"{"margin":26}"#).is_err());
    let (_, plan) = plan_with_media(&[], 218, 20, 200, Some(&limits)).unwrap();
    assert_eq!(plan.accounting_tokens, 450);
    assert_eq!(plan.safety_tokens, 50);
    assert!(plan_with_media(&[], 219, 20, 200, Some(&limits)).is_err());
    assert!(plan_with_media(&[], 1, 0, u64::MAX, Some(&limits)).is_err());
    let history = vec![("a".into(), "b".into())];
    let (selected, plan) = plan_with_media(&history, 213, 0, 200, Some(&limits)).unwrap();
    assert!(selected.is_empty());
    assert_eq!(plan.dropped_pairs, 1);
    assert_eq!(history[0].0, "a");
}

//! Two-stage context compaction (tool-output pruning + middle-slice cut plan)
//! and streaming repetition/loop guard to halt runaway generations early.

use serde_json::{json, Value};
use std::collections::HashMap;

/// Stage 1: Replace oversized tool outputs outside the recent tail window with
/// compact stubs so context stays lean without losing recent tool results.
pub fn prune_tool_outputs(
    turns: &[(String, String)],
    keep_recent: usize,
    max_bytes: usize,
) -> (Vec<(String, String)>, usize) {
    let cutoff = turns.len().saturating_sub(keep_recent);
    let mut pruned = 0usize;
    let out = turns
        .iter()
        .enumerate()
        .map(|(idx, (role, body))| {
            if idx < cutoff && role == "tool" && body.len() > max_bytes {
                pruned += 1;
                (
                    role.clone(),
                    format!("[pruned tool output: {} bytes omitted]", body.len()),
                )
            } else {
                (role.clone(), body.clone())
            }
        })
        .collect();
    (out, pruned)
}

/// Stage 2: Compute a deterministic middle-slice cut plan protecting the head
/// (system/initial prompt) and the recent tail token budget.
pub fn compaction_plan(
    turns: &[(String, String)],
    protect_head: usize,
    tail_byte_budget: usize,
) -> Value {
    if turns.len() <= protect_head + 2 {
        return json!({
            "should_compact": false,
            "cut_start": 0,
            "cut_end": 0,
            "protected_tail": turns.len(),
        });
    }
    let mut tail_bytes = 0usize;
    let mut cut_end = turns.len();
    for idx in (protect_head..turns.len()).rev() {
        let len = turns[idx].0.len() + turns[idx].1.len();
        if tail_bytes + len > tail_byte_budget && cut_end < turns.len() {
            break;
        }
        tail_bytes += len;
        cut_end = idx;
    }
    let should_compact = cut_end > protect_head;
    json!({
        "should_compact": should_compact,
        "cut_start": protect_head,
        "cut_end": cut_end,
        "middle_turns": cut_end.saturating_sub(protect_head),
        "protected_tail": turns.len().saturating_sub(cut_end),
        "tail_bytes": tail_bytes,
    })
}

/// Streaming degenerate repetition/loop detector (inspired by Hermes `repetition_guard.py`).
/// Tracks the trailing 16 KiB window and triggers when a normalized non-trivial line or
/// 60-character sliding window repeats >= 5 times.
#[derive(Default)]
pub struct RepetitionGuard {
    tail: String,
    tripped: bool,
}

impl RepetitionGuard {
    pub fn push(&mut self, delta: &str) -> bool {
        if self.tripped {
            return true;
        }
        self.tail.push_str(delta);
        if self.tail.len() > 16_384 {
            let mut cut = self.tail.len() - 16_384;
            while cut < self.tail.len() && !self.tail.is_char_boundary(cut) {
                cut += 1;
            }
            self.tail.drain(..cut);
        }
        if self.tail.len() < 400 {
            return false;
        }
        // Layer 1: Normalized line dominance (>= 6 identical non-trivial lines)
        let mut line_counts: HashMap<&str, usize> = HashMap::new();
        for line in self.tail.lines() {
            let trimmed = line.trim();
            if trimmed.len() >= 24 {
                let c = line_counts.entry(trimmed).or_insert(0);
                *c += 1;
                if *c >= 6 {
                    self.tripped = true;
                    return true;
                }
            }
        }
        // Layer 2: Fixed 60-byte stride window repetition
        let bytes = self.tail.as_bytes();
        if bytes.len() >= 360 {
            let mut win_counts: HashMap<&[u8], usize> = HashMap::new();
            for chunk in bytes.chunks(60) {
                if chunk.len() < 60 || chunk.iter().all(|b| b.is_ascii_whitespace()) {
                    continue;
                }
                let c = win_counts.entry(chunk).or_insert(0);
                *c += 1;
                if *c >= 5 {
                    self.tripped = true;
                    return true;
                }
            }
        }
        false
    }

    pub fn is_tripped(&self) -> bool {
        self.tripped
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repetition_guard_detects_runaway_loop_and_allows_normal_prose() {
        let mut clean = RepetitionGuard::default();
        assert!(!clean.push("Mars is a fast native macOS workspace with Rust and SwiftUI.\n"));

        let mut loopy = RepetitionGuard::default();
        let line = "This exact sentence keeps repeating forever in a loop.\n";
        let mut tripped = false;
        for _ in 0..8 {
            if loopy.push(line) {
                tripped = true;
                break;
            }
        }
        assert!(tripped);
        assert!(loopy.is_tripped());
    }

    #[test]
    fn two_stage_compaction_prunes_old_tools_and_plans_middle_cut() {
        let turns = vec![
            ("user".into(), "start".into()),
            ("tool".into(), "x".repeat(5000)),
            ("assistant".into(), "mid".into()),
            ("user".into(), "recent".into()),
            ("tool".into(), "y".repeat(5000)),
        ];
        let (pruned, count) = prune_tool_outputs(&turns, 2, 1024);
        assert_eq!(count, 1);
        assert!(pruned[1].1.contains("pruned tool output"));
        assert_eq!(pruned[4].1.len(), 5000);

        let plan = compaction_plan(&pruned, 1, 5050);
        assert_eq!(plan["should_compact"], true);
    }
}

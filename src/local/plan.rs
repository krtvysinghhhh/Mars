//! Bounded GGUF metadata reader for a conservative standard-attention estimate.
//! The trusted engine remains responsible for validating tensors and architecture support.
use std::{
    collections::BTreeMap,
    io::{self, Read},
};
const BAD: io::ErrorKind = io::ErrorKind::InvalidData;
pub struct Plan {
    pub architecture: String,
    pub context: u64,
    pub kv_bytes: u64,
    pub estimate: u64,
    pub file_type: Option<u64>,
    #[allow(dead_code)]
    pub(super) shape: [u64; 6],
}

fn number<const N: usize>(input: &mut impl Read) -> io::Result<u64> {
    let mut buf = [0; 8];
    input.read_exact(&mut buf[..N])?;
    Ok(u64::from_le_bytes(buf))
}
fn text(input: &mut impl Read) -> io::Result<String> {
    let n = number::<8>(input)?;
    if n == 0 || n > 256 {
        return Err(BAD.into());
    }
    let mut bytes = vec![0; n as usize];
    input.read_exact(&mut bytes)?;
    String::from_utf8(bytes).map_err(|_| BAD.into())
}
fn skip(input: &mut impl Read, n: u64) -> io::Result<()> {
    if io::copy(&mut input.take(n), &mut io::sink())? != n {
        return Err(BAD.into());
    }
    Ok(())
}
fn skip_values(input: &mut impl Read, kind: u64, count: u64) -> io::Result<()> {
    let width = match kind {
        0 | 1 | 7 => 1,
        2 | 3 => 2,
        4..=6 => 4,
        10..=12 => 8,
        8 => {
            for _ in 0..count {
                let bytes = number::<8>(input)?;
                skip(input, bytes)?;
            }
            return Ok(());
        }
        _ => return Err(BAD.into()),
    };
    skip(input, width * count)
}

pub fn plan(reader: impl Read, weights: u64, hardware: u64) -> io::Result<Plan> {
    let mut input = reader.take(32 << 20);
    let mut magic = [0; 4];
    input.read_exact(&mut magic)?;
    if &magic != b"GGUF" || !matches!(number::<4>(&mut input)?, 2 | 3) {
        return Err(BAD.into());
    }
    let tensors = number::<8>(&mut input)?;
    let fields = number::<8>(&mut input)?;
    if !(1..=1_000_000).contains(&tensors) || fields > 4096 {
        return Err(BAD.into());
    }
    let mut architecture = String::new();
    let mut dims = BTreeMap::new();
    for _ in 0..fields {
        let key = text(&mut input)?;
        let kind = number::<4>(&mut input)?;
        match (key.as_str(), kind) {
            ("general.architecture", 8) if architecture.is_empty() => {
                architecture = text(&mut input)?
            }
            ("general.architecture", _) => return Err(BAD.into()),
            (_, 4) => {
                let value = number::<4>(&mut input)?;
                if dims.insert(key, value).is_some() {
                    return Err(BAD.into());
                }
            }
            (_, 9) => {
                let ty = number::<4>(&mut input)?;
                let n = number::<8>(&mut input)?;
                if n > 2_000_000 {
                    return Err(BAD.into());
                }
                skip_values(&mut input, ty, n)?;
            }
            _ => skip_values(&mut input, kind, 1)?,
        }
    }
    // The locally verified PTQ1_0 hybrid has recurrent state in addition
    // to attention. Do not apply the standard-attention formula to arbitrary
    // hybrids or decide from the filename. Reserve a further 512 MiB for
    // recurrent state and scratch, and bound this profile to one 512 window.
    if architecture == "qwen35" {
        let expected = [
            ("embedding_length", 4096),
            ("block_count", 32),
            ("attention.head_count", 16),
            ("attention.head_count_kv", 4),
            ("attention.key_length", 256),
            ("attention.value_length", 256),
            ("ssm.conv_kernel", 4),
            ("ssm.state_size", 128),
            ("ssm.group_count", 16),
            ("ssm.time_step_rank", 32),
            ("ssm.inner_size", 4096),
            ("full_attention_interval", 4),
        ];
        if dims.get("general.file_type") != Some(&143)
            || dims.get("qwen35.context_length").copied().unwrap_or(0) < 512
            || expected
                .iter()
                .any(|(key, n)| dims.get(&format!("qwen35.{key}")) != Some(n))
        {
            return Err(io::ErrorKind::Unsupported.into());
        }
        // Charge all layers as attention for the KV upper estimate.
        let kv_bytes = 32 * 4 * (256 + 256) * 2 * 512;
        let estimate = weights.checked_add(kv_bytes + (1 << 30)).ok_or(BAD)?;
        if estimate > hardware / 2 {
            return Err(io::ErrorKind::OutOfMemory.into());
        }
        return Ok(Plan {
            architecture,
            context: 512,
            kv_bytes,
            estimate,
            shape: [4096, 32, 16, 4, 256, 256],
            file_type: Some(143),
        });
    }
    if !matches!(
        architecture.as_str(),
        "llama" | "qwen2" | "qwen3" | "mistral" | "gemma" | "gemma2"
    ) {
        return Err(io::ErrorKind::Unsupported.into());
    }
    let get = |k: &str| dims.get(&format!("{architecture}.{k}")).copied();
    let width = get("embedding_length").ok_or(BAD)?;
    let layers = get("block_count").ok_or(BAD)?;
    let heads = get("attention.head_count").ok_or(BAD)?;
    let kv_heads = get("attention.head_count_kv").unwrap_or(heads);
    let limit = get("context_length").ok_or(BAD)?;
    if width == 0
        || heads == 0
        || width % heads != 0
        || layers == 0
        || kv_heads == 0
        || heads % kv_heads != 0
    {
        return Err(BAD.into());
    }
    let k = get("attention.key_length").unwrap_or(width / heads);
    let v = get("attention.value_length").unwrap_or(width / heads);
    if k == 0 || v == 0 {
        return Err(BAD.into());
    }
    // Two bytes per K/V element with f16 caches. Keep half of physical RAM
    // for the OS and other processes, plus 512 MiB within the runtime budget.
    for context in [2048, 1024, 512] {
        if context > limit {
            continue;
        }
        let kv_bytes = [layers, kv_heads, k + v, 2, context]
            .into_iter()
            .try_fold(1u64, u64::checked_mul)
            .ok_or(BAD)?;
        let estimate = weights
            .checked_add(kv_bytes)
            .and_then(|n| n.checked_add(512 << 20))
            .ok_or(BAD)?;
        if estimate <= hardware / 2 {
            return Ok(Plan {
                architecture,
                context,
                kv_bytes,
                estimate,
                shape: [width, layers, heads, kv_heads, k, v],
                file_type: dims.get("general.file_type").copied(),
            });
        }
    }
    Err(io::ErrorKind::OutOfMemory.into())
}

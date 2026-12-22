use std::io::{self, Read};
use std::path::{Component, Path};
#[derive(Clone, Copy, PartialEq, Debug)]
pub enum Mode {
    LocalOnly,
    Fastest,
    Cheapest,
    Quality,
}
pub struct Model<'a> {
    pub name: &'a str,
    pub local: bool,
    pub approved: bool,
    pub cost: Option<u64>,
    pub latency_ms: u64,
    pub quality: u8,
    pub context: usize,
}
pub fn choose<'a>(
    models: &'a [Model<'a>],
    mode: Mode,
    tokens: usize,
    budget: u64,
) -> Option<&'a str> {
    models
        .iter()
        .filter(|m| {
            m.approved
                && m.context >= tokens
                && (mode != Mode::LocalOnly || m.local)
                && m.cost.is_some_and(|c| c <= budget)
        })
        .min_by_key(|m| match mode {
            Mode::Cheapest => m.cost.unwrap_or(u64::MAX),
            Mode::Fastest => m.latency_ms,
            _ => u64::from(255 - m.quality),
        })
        .map(|m| m.name)
}
pub fn fits(
    available: u64,
    reserve: u64,
    resident: &[u64],
    weights: u64,
    kv: u64,
    scratch: u64,
) -> bool {
    resident
        .iter()
        .copied()
        .chain([reserve, weights, kv, scratch])
        .try_fold(0u64, u64::checked_add)
        .is_some_and(|n| n <= available)
}
/// For trusted, static project trees only. This does not sandbox a changing filesystem.
pub fn preview(root: &Path, relative: &Path) -> io::Result<String> {
    if relative
        .components()
        .any(|c| !matches!(c, Component::Normal(_)))
    {
        return Err(io::ErrorKind::PermissionDenied.into());
    }
    let mut path = root.canonicalize()?;
    for part in relative.components() {
        if part.as_os_str().to_string_lossy().starts_with('.') {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        path.push(part);
        if path.symlink_metadata()?.is_symlink() {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
    }
    if !path.is_file() {
        return Err(io::ErrorKind::InvalidInput.into());
    }
    let mut text = String::new();
    std::fs::File::open(path)?
        .take(65537)
        .read_to_string(&mut text)?;
    if text.len() > 65536 {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(text)
}

//! Cross-platform operating system abstraction layer for Mars.
//!
//! Isolates OS-specific filesystem containment, process-tree management,
//! and standard application directory discovery so `mars-core` compiles and
//! runs natively on macOS (`aarch64-apple-darwin`), Windows
//! (`x86_64-pc-windows-msvc`, `aarch64-pc-windows-msvc`), and Linux.

pub mod fs;
pub mod paths;
pub mod process;

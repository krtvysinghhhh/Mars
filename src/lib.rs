pub mod agent;
pub mod context;
pub mod exec;
pub mod image;
pub mod mcp;
pub mod policy;
pub mod provider;
mod routing;
pub mod store;
pub mod tools;
pub mod workspace;

#[no_mangle]
pub extern "C" fn mars_abi_version() -> u32 {
    1
}

/// Client footprint in decimal bytes. Inference accounting belongs in a separate report.
#[no_mangle]
pub extern "C" fn mars_pressure(bytes: u64) -> u8 {
    match bytes {
        0..75_000_000 => 0,
        75_000_000..85_000_000 => 1,
        85_000_000..92_000_000 => 2,
        92_000_000..=100_000_000 => 3,
        _ => 4,
    }
}
pub mod apiserver;
pub mod codemode;
pub mod devices;
pub mod doctor;
pub mod download;
pub mod forge;
pub mod gateway;
pub mod gateway_daemon;
pub mod git_actions;
pub mod harness;
pub mod host;
pub mod hub;
pub mod local;
pub mod lsp;
pub mod memory_engine;
pub mod memory_files;
pub mod platform;
pub mod plugins;
pub mod rag;
pub mod remote;
pub mod remote_daemon;
pub mod secrets_op;
pub mod security_hook;
pub mod settings_policy;
pub mod skills;
pub mod subagent;
pub mod sync;
pub mod threads;
pub mod usage_stats;
pub mod web_tools;
pub mod workflow;

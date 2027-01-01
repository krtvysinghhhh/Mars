//! Cross-platform subprocess and process-tree lifecycle helpers.

use std::process::{Child, Command};

/// Terminates a child process and its owned descendant process tree.
pub fn terminate_process_tree(child: &mut Child) {
    let pid = child.id();
    #[cfg(unix)]
    {
        if pid > 0 {
            // SAFETY: negative PID targets the child's owned process group.
            unsafe {
                libc::kill(-(pid as i32), libc::SIGKILL);
            }
        }
        let _ = child.kill();
    }
    #[cfg(windows)]
    {
        if pid > 0 {
            let _ = Command::new("taskkill")
                .args(["/T", "/F", "/PID", &pid.to_string()])
                .status();
        }
        let _ = child.kill();
    }
    let _ = child.wait();
}

/// Configures a `Command` to isolate the child into its own process group where supported.
pub fn isolate_process_group(cmd: &mut Command) {
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        // SAFETY: `setpgid(0, 0)` is async-signal-safe and isolates child process cleanup.
        unsafe {
            cmd.pre_exec(|| {
                if libc::setpgid(0, 0) != 0 {
                    return Err(std::io::Error::last_os_error());
                }
                Ok(())
            });
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW);
    }
}

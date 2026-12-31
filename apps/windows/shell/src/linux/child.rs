//! A native child in its own process group, with a kernel parent-death signal.
use std::io;
use std::os::unix::process::CommandExt;
use std::process::{Child, Command};
use std::sync::mpsc::{self, Sender};

pub(crate) struct Guard {
    pid: i32,
    release: Option<Sender<()>>,
    thread: Option<std::thread::JoinHandle<()>>,
}

impl Drop for Guard {
    fn drop(&mut self) {
        // SAFETY: the child created this process group before exec. The group includes its
        // descendants; a negative pid addresses only that group, never Delia's group.
        unsafe { libc::kill(-self.pid, libc::SIGKILL) };
        self.release.take();
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

pub(crate) fn spawn(mut command: Command) -> io::Result<(Child, Guard)> {
    let (sent, answer) = mpsc::sync_channel(1);
    let (release, held) = mpsc::channel();
    let parent = std::process::id() as libc::pid_t;
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../../../../../shared/config/linux.json")).unwrap();
    let priority = config["workerNice"].as_i64().unwrap() as i32;
    // PR_SET_PDEATHSIG follows the creating thread, not just its process. Keep that thread
    // alive for exactly the child's lifetime, even when a short-lived caller started it.
    let thread = std::thread::Builder::new()
        .name("delia-child".into())
        .spawn(move || {
            // SAFETY: pre_exec uses only async-signal-safe system calls and constructs no heap data.
            unsafe {
                command.pre_exec(move || {
                    if libc::setpgid(0, 0) != 0
                        || libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL) != 0
                    {
                        return Err(io::Error::last_os_error());
                    }
                    let _ = libc::setpriority(libc::PRIO_PROCESS, 0, priority);
                    if libc::getppid() != parent {
                        libc::_exit(1);
                    }
                    Ok(())
                });
            }
            match command.spawn() {
                Ok(mut child) => {
                    if let Err(mpsc::SendError(Ok(returned))) = sent.send(Ok(child)) {
                        child = returned;
                        let _ = child.kill();
                        let _ = child.wait();
                    } else {
                        let _ = held.recv();
                    }
                }
                Err(error) => {
                    let _ = sent.send(Err(error));
                }
            }
        })?;
    let child = match answer.recv() {
        Ok(Ok(child)) => child,
        Ok(Err(error)) => {
            let _ = thread.join();
            return Err(error);
        }
        Err(_) => {
            let _ = thread.join();
            return Err(io::ErrorKind::BrokenPipe.into());
        }
    };
    let guard = Guard {
        pid: child.id() as i32,
        release: Some(release),
        thread: Some(thread),
    };
    Ok((child, guard))
}

/// All loopback-reachable listeners on `port` must be descriptors of this child. A missing
/// table, inaccessible descriptor list, or unrecognized row never authorizes a request.
pub(crate) fn listener(port: u16, child: u32) -> Option<bool> {
    let mut inodes = Vec::new();
    for family in ["tcp", "tcp6"] {
        let table = std::fs::read_to_string(format!("/proc/net/{family}")).ok()?;
        for line in table.lines().skip(1) {
            let fields: Vec<_> = line.split_whitespace().collect();
            if fields.len() < 10 {
                return None;
            }
            if fields[3] != "0A" {
                continue;
            }
            let (address, number) = fields[1].split_once(':')?;
            if u16::from_str_radix(number, 16).ok()? != port {
                continue;
            }
            let loopback = matches!(
                address,
                "00000000"
                    | "0100007F"
                    | "00000000000000000000000000000000"
                    | "0000000000000000FFFF00000100007F"
            );
            if loopback {
                inodes.push(fields[9].parse::<u64>().ok()?);
            }
        }
    }
    if inodes.is_empty() {
        return None;
    }
    let descriptors = std::fs::read_dir(format!("/proc/{child}/fd")).ok()?;
    let owned: Vec<_> = descriptors
        .filter_map(Result::ok)
        .filter_map(|entry| std::fs::read_link(entry.path()).ok())
        .filter_map(|path| {
            path.to_str()
                .and_then(|p| p.strip_prefix("socket:["))
                .and_then(|p| p.strip_suffix(']'))
                .and_then(|s| s.parse::<u64>().ok())
        })
        .collect();
    Some(
        inodes
            .into_iter()
            .all(|inode| inode != 0 && owned.contains(&inode)),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    // spec: summary R28. A healthy endpoint belonging to somebody else is never trusted.
    #[test]
    fn listener_ownership_is_checked_before_any_call_content_is_sent() {
        let socket = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = socket.local_addr().unwrap().port();
        assert_eq!(listener(port, std::process::id()), Some(true));
        assert_ne!(listener(port, u32::MAX), Some(true));
        drop(socket);
        crate::local_engine::tests::assert_listener_closed(port);
    }
    // spec: summary R28. A worker that asked for the server may finish without killing it.
    #[test]
    fn a_child_outlives_its_caller_and_ends_with_its_guard() {
        let (mut child, guard) = std::thread::spawn(|| {
            let mut command = Command::new("sleep");
            command.arg("30");
            spawn(command).unwrap()
        })
        .join()
        .unwrap();
        assert!(child.try_wait().unwrap().is_none());
        drop(guard);
        assert!(!child.wait().unwrap().success());
    }
}

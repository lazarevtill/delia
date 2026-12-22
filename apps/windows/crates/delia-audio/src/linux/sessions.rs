// Spec: docs/specs/detection.md R1 R7.
use crate::linux::server::Server;
use libpulse_binding::context::subscribe::InterestMaskSet;
use std::{io, sync::Arc};

pub type Waker = Arc<dyn Fn() + Send + Sync>;
pub struct SessionWatch {
    server: Server,
}

impl SessionWatch {
    pub fn start(waker: Waker) -> io::Result<Self> {
        Ok(Self {
            server: Server::start(
                InterestMaskSet::SOURCE | InterestMaskSet::SOURCE_OUTPUT | InterestMaskSet::SERVER,
                Arc::new(move |_| waker()),
            )?,
        })
    }
    pub fn holding(&mut self) -> io::Result<Vec<String>> {
        self.server.state().map(|s| s.holding())
    }
}

pub fn process_name(pid: u32) -> Option<String> {
    std::fs::read_link(format!("/proc/{pid}/exe"))
        .ok()?
        .file_name()?
        .to_str()
        .map(str::to_owned)
}

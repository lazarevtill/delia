// Spec: docs/specs/recording.md R16.
use crate::{Source, linux::server::Server};
use libpulse_binding::context::subscribe::InterestMaskSet;
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

pub struct DeviceWatch {
    _server: Server,
    microphone: Arc<AtomicBool>,
    system: Arc<AtomicBool>,
}

impl DeviceWatch {
    pub fn start() -> Option<Self> {
        let microphone = Arc::new(AtomicBool::new(false));
        let system = Arc::new(AtomicBool::new(false));
        let (mic, output) = (microphone.clone(), system.clone());
        let server = Server::start(
            InterestMaskSet::SOURCE
                | InterestMaskSet::SINK
                | InterestMaskSet::SERVER
                | InterestMaskSet::CARD,
            Arc::new(move |_| {
                mic.store(true, Ordering::Relaxed);
                output.store(true, Ordering::Relaxed);
            }),
        )
        .inspect_err(|_| delia_core::log::log("could not watch the audio devices", &[]))
        .ok()?;
        Some(Self {
            _server: server,
            microphone,
            system,
        })
    }

    pub(crate) fn mark(&self, source: Source) -> Arc<AtomicBool> {
        match source {
            Source::Microphone => self.microphone.clone(),
            Source::System => self.system.clone(),
        }
    }
}

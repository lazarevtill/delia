//! One native event loop, asleep until the audio server or its owner signals it.

use libpulse_binding as pulse;
use pulse::callbacks::ListResult;
use pulse::context::subscribe::{Facility, InterestMaskSet};
use pulse::context::{Context, FlagSet, State};
use pulse::mainloop::api::Mainloop as _;
use pulse::mainloop::events::io::FlagSet as IoFlags;
use pulse::mainloop::standard::{IterateResult, Mainloop};
use std::cell::{Cell, RefCell};
use std::collections::HashSet;
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::net::UnixStream;
use std::rc::Rc;
use std::sync::{Arc, mpsc};
use std::thread::JoinHandle;
use std::time::Duration;

enum Command {
    Read(mpsc::Sender<io::Result<AudioState>>),
    Stop,
}

pub(crate) struct Server {
    commands: mpsc::Sender<Command>,
    wake: UnixStream,
    thread: Option<JoinHandle<()>>,
}

fn timeout() -> Duration {
    Duration::from_millis(crate::config().device_answer_ms)
}
fn failed() -> io::Error {
    io::Error::other("audio server unavailable")
}

pub(super) fn display_name() -> io::Result<String> {
    let app: serde_json::Value = serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/config/app.json"
    )))
    .map_err(io::Error::other)?;
    app["displayName"]
        .as_str()
        .map(str::to_owned)
        .ok_or_else(failed)
}

impl Server {
    pub(crate) fn start(
        mask: InterestMaskSet,
        changed: Arc<dyn Fn(Option<Facility>) + Send + Sync>,
    ) -> io::Result<Self> {
        let (wake, mut reader) = UnixStream::pair()?;
        reader.set_nonblocking(true)?;
        wake.set_nonblocking(true)?;
        let (commands, receive) = mpsc::channel();
        let (ready, answer) = mpsc::channel();
        let thread = std::thread::Builder::new()
            .name("delia-audio-events".into())
            .spawn(move || {
                let run = || -> io::Result<()> {
                    let mut mainloop = Mainloop::new().ok_or_else(failed)?;
                    let mut context =
                        Context::new(&mainloop, &display_name()?).ok_or_else(failed)?;
                    let stop = Rc::new(Cell::new(false));
                    let stopping = Rc::clone(&stop);
                    let pending = Rc::new(RefCell::new(Vec::new()));
                    let received = Rc::clone(&pending);
                    let _wake_event = mainloop
                        .new_io_event(
                            reader.as_raw_fd(),
                            IoFlags::INPUT,
                            Box::new(move |_, _, _| {
                                let mut bytes = [0; 64];
                                while reader.read(&mut bytes).is_ok_and(|n| n > 0) {}
                                for command in receive.try_iter() {
                                    match command {
                                        Command::Stop => stopping.set(true),
                                        Command::Read(reply) => received.borrow_mut().push(reply),
                                    }
                                }
                            }),
                        )
                        .ok_or_else(failed)?;
                    context.set_subscribe_callback(Some(Box::new(move |facility, _, _| {
                        changed(facility)
                    })));
                    context
                        .connect(None, FlagSet::NOAUTOSPAWN, None)
                        .map_err(|_| failed())?;
                    let mut subscribed = false;
                    while !stop.get() {
                        match context.get_state() {
                            State::Failed | State::Terminated => return Err(failed()),
                            State::Ready if !subscribed => {
                                subscribed = true;
                                let ready = ready.clone();
                                context.subscribe(mask, move |ok| {
                                    let _ = ready.send(if ok { Ok(()) } else { Err(failed()) });
                                });
                            }
                            _ => {}
                        }
                        for reply in pending.borrow_mut().drain(..) {
                            snapshot(&context, reply);
                        }
                        if matches!(
                            mainloop.iterate(true),
                            IterateResult::Err(_) | IterateResult::Quit(_)
                        ) {
                            return Err(failed());
                        }
                    }
                    context.set_subscribe_callback(None);
                    context.disconnect();
                    Ok(())
                };
                if let Err(error) = run() {
                    let _ = ready.send(Err(error));
                }
            })?;
        let server = Self {
            commands,
            wake,
            thread: Some(thread),
        };
        answer.recv_timeout(timeout()).map_err(|_| {
            io::Error::new(io::ErrorKind::TimedOut, "audio server did not answer")
        })??;
        Ok(server)
    }

    fn send(&self, command: Command) -> io::Result<()> {
        self.commands.send(command).map_err(|_| failed())?;
        match (&self.wake).write(&[1]) {
            Ok(_) => Ok(()),
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => Ok(()),
            Err(e) => Err(e),
        }
    }

    pub(crate) fn state(&self) -> io::Result<AudioState> {
        let (send, receive) = mpsc::channel();
        self.send(Command::Read(send))?;
        receive
            .recv_timeout(timeout())
            .map_err(|_| io::Error::new(io::ErrorKind::TimedOut, "audio sessions did not answer"))?
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.send(Command::Stop);
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

#[derive(Default)]
pub(crate) struct AudioState {
    pub microphones: HashSet<String>,
    pub monitors: std::collections::HashMap<String, String>,
    microphone_ids: HashSet<u32>,
    outputs: Vec<(u32, u32)>,
}
impl AudioState {
    pub(crate) fn holding(&self) -> Vec<String> {
        let mut names = Vec::new();
        for &(source, pid) in &self.outputs {
            if self.microphone_ids.contains(&source)
                && pid != std::process::id()
                && let Some(name) = super::super::sessions::process_name(pid)
                && !names.contains(&name)
            {
                names.push(name);
            }
        }
        names
    }
}

#[derive(Default)]
struct Snapshot {
    data: AudioState,
    finished: usize,
    reply: Option<mpsc::Sender<io::Result<AudioState>>>,
}
impl Snapshot {
    fn end(&mut self, ok: bool) {
        if !ok {
            if let Some(reply) = self.reply.take() {
                let _ = reply.send(Err(failed()));
            }
            return;
        }
        self.finished += 1;
        if self.finished == 3
            && let Some(reply) = self.reply.take()
        {
            let _ = reply.send(Ok(std::mem::take(&mut self.data)));
        }
    }
}

fn snapshot(context: &Context, reply: mpsc::Sender<io::Result<AudioState>>) {
    let state = Rc::new(RefCell::new(Snapshot {
        reply: Some(reply),
        ..Snapshot::default()
    }));
    let sources = Rc::clone(&state);
    context.introspect().get_source_info_list(move |result| {
        let mut state = sources.borrow_mut();
        match result {
            ListResult::Item(info) => {
                if info.monitor_of_sink.is_none()
                    && let Some(name) = &info.name
                {
                    state.data.microphone_ids.insert(info.index);
                    state.data.microphones.insert(name.to_string());
                }
            }
            ListResult::End => state.end(true),
            ListResult::Error => state.end(false),
        }
    });
    let sinks = Rc::clone(&state);
    context.introspect().get_sink_info_list(move |result| {
        let mut state = sinks.borrow_mut();
        match result {
            ListResult::Item(info) => {
                if let (Some(name), Some(monitor)) = (&info.name, &info.monitor_source_name) {
                    state
                        .data
                        .monitors
                        .insert(name.to_string(), monitor.to_string());
                }
            }
            ListResult::End => state.end(true),
            ListResult::Error => state.end(false),
        }
    });
    context
        .introspect()
        .get_source_output_info_list(move |result| {
            let mut state = state.borrow_mut();
            match result {
                ListResult::Item(info) => {
                    if !info.corked
                        && let Some(pid) = info
                            .proplist
                            .get_str("application.process.id")
                            .and_then(|s| s.parse::<u32>().ok())
                            .filter(|&p| p > 0)
                    {
                        state.data.outputs.push((info.source, pid));
                    }
                }
                ListResult::End => state.end(true),
                ListResult::Error => state.end(false),
            }
        });
}

#[cfg(test)]
mod tests {
    use super::*;
    // spec: detection R1 R7
    #[test]
    fn a_monitor_and_our_own_capture_never_count_as_another_apps_microphone() {
        let own = std::process::id();
        let state = AudioState {
            microphone_ids: HashSet::from([1]),
            outputs: vec![(1, own), (2, own)],
            ..AudioState::default()
        };
        assert!(state.holding().is_empty());
    }

    // spec: detection R7
    #[test]
    fn a_failed_or_incomplete_server_read_cannot_report_an_empty_microphone_snapshot() {
        let (send, receive) = mpsc::channel();
        let mut snapshot = Snapshot {
            reply: Some(send),
            ..Snapshot::default()
        };
        snapshot.end(true);
        assert!(matches!(receive.try_recv(), Err(mpsc::TryRecvError::Empty)));
        snapshot.end(false);
        assert!(receive.recv().unwrap().is_err());
        snapshot.end(true);
        assert!(snapshot.reply.is_none());
    }
}

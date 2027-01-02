// Spec: docs/specs/mcp.md R2 R3 R11
//! Keep reading cancellation notifications during a scan. Only the consumer touches
//! the library, changes the negotiated revision or writes to the output pipe.

use super::{CONFIG, Server, parse_error};
use serde_json::Value;
use std::io::{self, BufRead, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{Receiver, SyncSender, sync_channel};
use std::sync::{Arc, Weak};

struct Request {
    message: Option<Value>, // None means a parse error, including invalid UTF-8.
    cancelled: AtomicBool,
}

fn channel() -> (SyncSender<Arc<Request>>, Receiver<Arc<Request>>) {
    // The consumer holds one more request while processing it.
    sync_channel(CONFIG.limits.pending_requests - 1)
}

fn receive(mut input: impl BufRead, sender: SyncSender<Arc<Request>>) {
    // Weak references expire as each response is committed. A late notification
    // cannot cancel a subsequent request, even if a client reuses the id.
    let mut pending: Vec<Weak<Request>> = Vec::new();
    let mut line = Vec::new();
    loop {
        line.clear();
        if !matches!(input.read_until(b'\n', &mut line), Ok(n) if n > 0) {
            break;
        }
        let text = std::str::from_utf8(&line).ok();
        if text.is_some_and(|s| s.trim().is_empty()) {
            continue;
        }
        let message = text.and_then(|s| serde_json::from_str::<Value>(s).ok());
        let mut track = false;
        if let Some(object) = message.as_ref().and_then(Value::as_object)
            && object.get("jsonrpc").and_then(Value::as_str) == Some("2.0")
            && let Some(method) = object.get("method").and_then(Value::as_str)
        {
            if !object.contains_key("id") {
                if method == "notifications/cancelled"
                    && let Some(params) = object.get("params")
                    && params.get("reason").is_none_or(Value::is_string)
                    && let Some(id) = params.get("requestId")
                    && (id.is_string() || id.is_i64() || id.is_u64())
                {
                    for job in pending.iter().filter_map(Weak::upgrade) {
                        if job.message.as_ref().and_then(|m| m.get("id")) == Some(id) {
                            job.cancelled.store(true, Ordering::Relaxed);
                        }
                    }
                }
                continue;
            }
            track = method != "initialize";
        }
        let job = Arc::new(Request {
            message,
            cancelled: AtomicBool::new(false),
        });
        if track {
            pending.retain(|weak| weak.strong_count() != 0);
            pending.push(Arc::downgrade(&job));
        }
        if sender.send(job).is_err() {
            break;
        }
    }
}

impl Server {
    /// R11: the blocking reader and bounded queue both sleep between requests.
    /// EOF drains accepted work. A closed output ends the helper even with stdin open.
    pub fn serve_stdio(&mut self) {
        let (sender, receiver) = channel();
        std::thread::spawn(move || receive(io::stdin().lock(), sender));
        let _ = self.write_replies(receiver, io::stdout().lock());
    }

    fn write_replies(
        &mut self,
        receiver: Receiver<Arc<Request>>,
        mut output: impl Write,
    ) -> io::Result<()> {
        for job in receiver {
            if job.cancelled.load(Ordering::Relaxed) {
                continue;
            }
            let response = match &job.message {
                Some(message) => self
                    .reply(message, &job.cancelled)
                    .map(|answer| answer.to_string()),
                None => Some(parse_error()),
            };
            if let Some(line) = response
                && !job.cancelled.load(Ordering::Relaxed)
            {
                drop(job);
                writeln!(output, "{line}")?;
                output.flush()?;
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Labels, Library};

    // spec: mcp R3 R4 R5 R11
    #[test]
    fn cancel_only_requests_that_are_pending_before_the_notification() {
        let data: Value = serde_json::from_str(include_str!(
            "../../../../../shared/fixtures/mcp/cancellation.json"
        ))
        .unwrap();
        for case in data["cases"].as_array().unwrap() {
            let messages = case["messages"].as_array().unwrap();
            assert!(messages.len() < CONFIG.limits.pending_requests);
            let input = messages
                .iter()
                .map(Value::to_string)
                .collect::<Vec<_>>()
                .join("\n");
            let (tx, rx) = channel();
            receive(input.as_bytes(), tx);
            let mut output = Vec::new();
            let mut server = Server::new(
                Library::none(),
                "1",
                Labels {
                    transcript: String::new(),
                    minutes: String::new(),
                    my_notes: String::new(),
                    summary: String::new(),
                },
            );
            server.write_replies(rx, &mut output).unwrap();
            let ids: Vec<Value> = output
                .lines()
                .map(|line| serde_json::from_str::<Value>(&line.unwrap()).unwrap()["id"].take())
                .collect();
            assert_eq!(Value::Array(ids), case["replyIds"], "{}", case["name"]);
        }
    }
}

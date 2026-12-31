//! Engine POSTs on Windows. Winsock can leave a blocking read pending after socket shutdown.
//! Wait on a nonblocking socket and a cancellation event together, with no polling interval.
//! Keep ureq's resolver, CONNECT tunnels, rustls and all HTTP handling above this transport.
use mio::net::TcpStream;
use mio::{Events, Interest, Poll, Token, Waker};
use std::io::{self, ErrorKind, Read, Write};
use std::net::SocketAddr;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};
use ureq::unversioned::resolver::DefaultResolver;
use ureq::unversioned::transport::{
    Buffers, ConnectProxyConnector, ConnectionDetails, Connector, Either, LazyBuffers, NextTimeout,
    RustlsConnector, ShutdownHandle, Transport,
};
use ureq::{Agent, Error, ProxyProtocol};

pub(super) fn agent(config: ureq::config::Config) -> Agent {
    let connector =
        ().chain(ConnectProxyConnector::default())
            .chain(EngineSocket)
            .chain(RustlsConnector::default());
    Agent::with_parts(config, connector, DefaultResolver::default())
}

#[derive(Debug)]
struct EngineSocket;

impl<In: Transport> Connector<In> for EngineSocket {
    type Out = Either<In, Connection>;

    fn connect(
        &self,
        details: &ConnectionDetails,
        chained: Option<In>,
    ) -> Result<Option<Self::Out>, Error> {
        if let Some(tunnel) = chained {
            return Ok(Some(Either::A(tunnel)));
        }
        if let Some(proxy) = details.config.proxy()
            && !matches!(proxy.protocol(), ProxyProtocol::Http | ProxyProtocol::Https)
            && !proxy.is_no_proxy(details.uri)
        {
            // A configured, unsupported proxy must not turn into a direct engine request.
            return Err(Error::InvalidProxyUrl);
        }
        let started = Instant::now();
        let mut last = Error::Io(ErrorKind::ConnectionRefused.into());
        for (i, addr) in details.addrs.iter().enumerate() {
            // A dead first address must leave time for the other address family.
            let mut timeout = details.timeout;
            let left = remaining(started, timeout)?;
            timeout.after = (left / (details.addrs.len() - i) as u32).into();
            match Connection::open(details, *addr, timeout) {
                Ok(connected) => return Ok(Some(Either::B(connected))),
                Err(Error::Io(e)) if e.kind() == ErrorKind::NotConnected => return Err(e.into()),
                Err(e) => last = e,
            }
        }
        Err(last)
    }
}

#[derive(Debug)]
struct Stop {
    stopped: AtomicBool,
    wake: Waker,
}

impl ShutdownHandle for Stop {
    fn shutdown(&self) {
        self.stopped.store(true, Ordering::Release);
        let _ = self.wake.wake();
    }
}

#[derive(Debug)]
struct Socket {
    stream: TcpStream,
    stop: Arc<Stop>,
    poll: Poll,
    events: Events,
}

fn remaining(started: Instant, timeout: NextTimeout) -> Result<Duration, Error> {
    timeout
        .after
        .checked_sub(started.elapsed())
        .filter(|left| !left.is_zero())
        .ok_or(Error::Timeout(timeout.reason))
}

impl Socket {
    fn wait(&mut self, started: Instant, timeout: NextTimeout) -> Result<(), Error> {
        loop {
            let left = remaining(started, timeout)?;
            match self.poll.poll(&mut self.events, Some(left)) {
                Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                Err(e) => return Err(e.into()),
                Ok(()) if self.stop.stopped.load(Ordering::Acquire) => {
                    return Err(io::Error::from(ErrorKind::NotConnected).into());
                }
                Ok(()) if self.events.is_empty() => continue,
                Ok(()) => return Ok(()),
            }
        }
    }

    /// Keep a single deadline through partial writes, stale readiness and interrupted waits.
    fn perform<T>(
        &mut self,
        timeout: NextTimeout,
        mut action: impl FnMut(&mut TcpStream) -> io::Result<T>,
    ) -> Result<T, Error> {
        let started = Instant::now();
        loop {
            if self.stop.stopped.load(Ordering::Acquire) {
                return Err(io::Error::from(ErrorKind::NotConnected).into());
            }
            remaining(started, timeout)?;
            match action(&mut self.stream) {
                Ok(value) => return Ok(value),
                Err(e) if e.kind() == ErrorKind::Interrupted => continue,
                Err(e) if e.kind() == ErrorKind::WouldBlock => (),
                Err(e) => return Err(e.into()),
            }
            self.wait(started, timeout)?;
        }
    }
}

#[derive(Debug)]
struct Connection {
    socket: Socket,
    buffers: LazyBuffers,
}

impl Connection {
    fn open(
        details: &ConnectionDetails,
        addr: SocketAddr,
        timeout: NextTimeout,
    ) -> Result<Self, Error> {
        let poll = Poll::new()?;
        let stop = Arc::new(Stop {
            stopped: AtomicBool::new(false),
            wake: Waker::new(poll.registry(), Token(0))?,
        });
        (details.register_shutdown)(Arc::downgrade(&stop) as std::sync::Weak<dyn ShutdownHandle>)?;
        let mut stream = TcpStream::connect(addr)?;
        poll.registry().register(
            &mut stream,
            Token(1),
            Interest::READABLE | Interest::WRITABLE,
        )?;
        let mut socket = Socket {
            stream,
            stop,
            poll,
            events: Events::with_capacity(2),
        };
        let started = Instant::now();
        loop {
            socket.wait(started, timeout)?;
            if let Some(error) = socket.stream.take_error()? {
                return Err(error.into());
            }
            match socket.stream.peer_addr() {
                Err(e) if e.kind() == ErrorKind::NotConnected => continue,
                Err(e) => return Err(e.into()),
                Ok(_) => break,
            }
        }
        let config = details.config;
        socket.stream.set_nodelay(config.no_delay())?;
        let buffers = LazyBuffers::new(config.input_buffer_size(), config.output_buffer_size());
        Ok(Self { socket, buffers })
    }
}

impl Transport for Connection {
    fn buffers(&mut self) -> &mut dyn Buffers {
        &mut self.buffers
    }

    fn transmit_output(&mut self, amount: usize, timeout: NextTimeout) -> Result<(), Error> {
        let mut bytes = &self.buffers.output()[..amount];
        self.socket.perform(timeout.for_write(), |stream| {
            while !bytes.is_empty() {
                let written = stream.write(bytes)?;
                if written == 0 {
                    return Err(ErrorKind::WriteZero.into());
                }
                bytes = &bytes[written..];
            }
            Ok(())
        })
    }

    fn await_input(&mut self, timeout: NextTimeout) -> Result<bool, Error> {
        let input = self.buffers.input_append_buf();
        let count = self
            .socket
            .perform(timeout.for_read(), |stream| stream.read(input))?;
        self.buffers.input_appended(count);
        Ok(count > 0)
    }

    fn is_open(&mut self) -> bool {
        // One agent per POST. Never return its socket to the idle pool.
        false
    }
}

#[cfg(test)]
mod tests {
    use super::agent;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::time::Duration;
    use ureq::{Agent, Proxy};

    fn through(proxy: &str) -> Agent {
        agent(
            Agent::config_builder()
                .proxy(Some(Proxy::new(proxy).unwrap()))
                .timeout_global(Some(Duration::from_secs(5)))
                .build(),
        )
    }

    // spec: summary R8. Only the proxy is listening. It must see CONNECT then a TLS handshake.
    #[test]
    fn an_https_engine_still_starts_tls_inside_the_proxy_tunnel() {
        let proxy = TcpListener::bind("127.0.0.1:0").unwrap();
        let client = through(&format!("http://{}", proxy.local_addr().unwrap()));
        let (sent, done) = std::sync::mpsc::channel();
        let seen = std::thread::spawn(move || {
            let (stream, _) = proxy.accept().unwrap();
            stream
                .set_read_timeout(Some(Duration::from_secs(4)))
                .unwrap();
            let mut reader = BufReader::new(stream);
            let mut first = String::new();
            reader.read_line(&mut first).unwrap();
            assert!(first.starts_with("CONNECT 127.0.0.1:1 "));
            loop {
                let mut line = String::new();
                assert_ne!(reader.read_line(&mut line).unwrap(), 0);
                if line == "\r\n" {
                    break;
                }
            }
            reader
                .get_mut()
                .write_all(b"HTTP/1.1 200 OK\r\n\r\n")
                .unwrap();
            let mut record = [0; 2];
            reader.read_exact(&mut record).unwrap();
            assert_eq!(record, [22, 3], "TLS handshake");
            sent.send(()).unwrap();
        });
        assert!(client.post("https://127.0.0.1:1/").send("hello").is_err());
        done.recv_timeout(Duration::from_secs(5)).unwrap();
        seen.join().unwrap();
    }

    // spec: summary R8. A proxy that Delia cannot use does not mean it can bypass it.
    #[test]
    fn an_unsupported_proxy_never_sends_directly() {
        let target = TcpListener::bind("127.0.0.1:0").unwrap();
        target.set_nonblocking(true).unwrap();
        let client = through("socks5://127.0.0.1:1");
        let url = format!("http://{}", target.local_addr().unwrap());
        assert!(client.post(&url).send("hello").is_err());
        assert_eq!(
            target.accept().unwrap_err().kind(),
            std::io::ErrorKind::WouldBlock
        );
    }
}

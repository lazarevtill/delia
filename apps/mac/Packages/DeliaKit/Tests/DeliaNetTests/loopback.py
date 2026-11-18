"""Loopback-only downloader, webhook and summary engine fixture for DownloadTests.swift, WebhookPostTests.swift and
EnginePostTests.swift. argv: isolated output directory.

It binds 127.0.0.1 on an ephemeral port, writes the port to port.txt, logs each request to requests.jsonl and, for
/stall, whether the client closed its connection to closed.jsonl. The path names the behaviour; once-<mode> behaves as
<mode> on its first request and as /model afterwards, so a retry can succeed.
"""
import http.server, json, pathlib, re, sys, time
root = pathlib.Path(sys.argv[1]); root.mkdir(parents=True, exist_ok=True)
body = bytes(range(256)) * 16
seen = set()
redirects = {
    'redirect': 'https://outside.invalid/model',
    'hop': 'https://huggingface.co/model',
    'hop-relative': '/model',
    'hop-http': 'http://huggingface.co/model',
    'loop': 'https://huggingface.co/loop',
}
def log(name, entry):
    with (root / name).open('a') as stream:
        stream.write(json.dumps(entry) + '\n')
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        log('requests.jsonl', {'route': self.path, 'range': self.headers.get('Range'), 'headers': dict(self.headers)})
        mode = self.path.removeprefix('/')
        if mode.startswith('once-'):
            mode = mode.removeprefix('once-') if self.path not in seen else 'model'
            seen.add(self.path)
        if mode in redirects:
            self.send_response(302); self.send_header('Location', redirects[mode]); self.end_headers(); return
        if mode in ('late', 'delay'):
            time.sleep(3 if mode == 'late' else 0.5)
        match = re.fullmatch(r'bytes=(\d+)-', self.headers.get('Range', 'bytes=0-'))
        if not match:
            self.send_response(400); self.end_headers(); return
        start = int(match[1]); ranged = 'Range' in self.headers
        if mode == '416' or start >= len(body):
            self.send_response(416); self.end_headers(); return
        if mode == 'unsolicited': ranged = True
        if mode == 'ignore': start = 0; ranged = False
        payload = (b'x' * len(body) if mode == 'bad' else body)[start:]
        if mode in ('oversize', 'chunked-over'): payload += b'x'
        if mode == 'chunked-over':
            self.protocol_version = 'HTTP/1.1'
        self.send_response(206 if ranged else 200)
        self.send_header('Set-Cookie', 'session=loopback')
        if ranged:
            ranges = {
                'wrong-range': f'bytes {start + 1}-{len(body) - 1}/{len(body)}',
                'range-end': f'bytes {start}-{len(body) - 2}/{len(body)}',
                'range-total': f'bytes {start}-{len(body) - 1}/{len(body) + 1}',
                'range-malformed': f'bytes={start}-{len(body) - 1}/{len(body)}',
            }
            if mode != 'range-missing':
                self.send_header('Content-Range', ranges.get(mode, f'bytes {start}-{len(body) - 1}/{len(body)}'))
        if mode == 'chunked-over':
            self.send_header('Transfer-Encoding', 'chunked'); self.send_header('Connection', 'close')
        else:
            self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        try:
            if mode == 'chunked-over':
                self.wfile.write(b'%x\r\n%s\r\n0\r\n\r\n' % (len(payload), payload)); return
            if mode in ('truncate', 'stall'):
                self.wfile.write(payload[:1024]); self.wfile.flush(); self.close_connection = True
                time.sleep(0.2)  # the client reads and saves this buffer before the connection ends
                if mode == 'stall':
                    self.connection.settimeout(10)
                    try: closed = self.connection.recv(1) == b''
                    except ConnectionResetError: closed = True
                    except TimeoutError: closed = False
                    log('closed.jsonl', {'route': self.path, 'closed': closed})
                return
            self.wfile.write(payload)
        except (BrokenPipeError, ConnectionResetError): pass
    def do_POST(self):
        # A webhook's POST: /hook-ok answers 204, /hook-500 500, /hook-moved a redirect to /hook-ok, /hook-slow after 3 s,
        # /hook-big a 4096-byte answer.
        payload = self.rfile.read(int(self.headers.get('Content-Length', '0')))
        log('requests.jsonl', {'route': self.path, 'method': 'POST', 'headers': dict(self.headers), 'body': payload.decode('utf-8', 'replace')})
        if self.path.startswith('/engine-'):
            # A summary engine: /engine-ok answers 200 with JSON, /engine-moved a redirect to /engine-ok, /engine-slow the
            # same after 2.5 s, /engine-large a 4096-byte answer, /engine-401 an error with its message.
            mode = self.path.removeprefix('/engine-')
            if mode == 'slow': time.sleep(2.5)
            status, answer = {'moved': (302, b''), 'large': (200, b'x' * 4096),
                              '401': (401, b'{"error": {"message": "invalid x-api-key"}}')}.get(mode, (200, b'{"ok": true}'))
            self.send_response(status)
            if mode == 'moved': self.send_header('Location', '/engine-ok')
            self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(answer))); self.end_headers()
            try: self.wfile.write(answer)
            except (BrokenPipeError, ConnectionResetError): pass
            return
        mode = self.path.removeprefix('/hook-')
        if mode == 'moved':
            self.send_response(302); self.send_header('Location', '/hook-ok'); self.send_header('Content-Length', '0'); self.end_headers(); return
        if mode == 'slow': time.sleep(3)
        answer = b'x' * 4096 if mode == 'big' else b''
        self.send_response(500 if mode == '500' else 200 if mode == 'big' else 204)
        self.send_header('Content-Length', str(len(answer))); self.end_headers()
        try: self.wfile.write(answer)
        except (BrokenPipeError, ConnectionResetError): pass
server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
(root / 'port.tmp').write_text(str(server.server_port)); (root / 'port.tmp').rename(root / 'port.txt')
server.serve_forever()

// Delia's update server (docs/operations/updates.md): a Cloudflare Worker in front of the R2 bucket `RELEASES`, which
// only `tools/release.py` writes. It serves each platform's release list, the installers they name, and /download and
// /download/mac, the newest installer for a person's browser. It keeps nothing about who asks.

const HEADERS = { "x-content-type-options": "nosniff" };
// The list of each platform, by its path, and where a list names the installer.
const LISTS = {
  "/latest.json": (list) => JSON.parse(list.release)["windows-x86_64"].file,
  "/latest-mac.json": (list) => list["macos-arm64"].file,
};
const DOWNLOADS = { "/download": "/latest.json", "/download/mac": "/latest-mac.json" };
const plain = (status, text) => new Response(text, { status, headers: { ...HEADERS, "content-type": "text/plain" } });

export default {
  async fetch(request, env) {
    if (request.method !== "GET" && request.method !== "HEAD") {
      return plain(405, "Method not allowed");
    }
    const { pathname } = new URL(request.url);
    if (Object.hasOwn(LISTS, pathname)) {
      const list = await env.RELEASES.get(pathname.slice(1));
      return list === null
        ? plain(404, "Not found")
        : new Response(list.body, { headers: { ...HEADERS, "content-type": "application/json", "cache-control": "no-cache" } });
    }
    if (Object.hasOwn(DOWNLOADS, pathname)) {
      const path = DOWNLOADS[pathname];
      const list = await env.RELEASES.get(path.slice(1));
      if (list === null) {
        return plain(404, "Not found");
      }
      const file = LISTS[path](await list.json());
      return new Response(null, { status: 302, headers: { ...HEADERS, location: `/files/${file}`, "cache-control": "no-cache" } });
    }
    const name = /^\/files\/([A-Za-z0-9._-]+\.(?:exe|dmg))$/.exec(pathname)?.[1];
    if (name === undefined) {
      return plain(404, "Not found");
    }
    return file(request, env, name);
  },
};

/** An installer, whole or, for a download that goes on, from the byte `Range: bytes=<from>-` asks for. */
async function file(request, env, name) {
  const from = Number(/^bytes=(\d+)-$/.exec(request.headers.get("range") ?? "")?.[1] ?? 0);
  const head = await env.RELEASES.head(`files/${name}`);
  if (head === null) {
    return plain(404, "Not found");
  }
  if (from > 0 && from >= head.size) {
    return new Response(null, { status: 416, headers: { ...HEADERS, "content-range": `bytes */${head.size}` } });
  }
  const headers = {
    ...HEADERS,
    "content-type": "application/octet-stream",
    "content-disposition": `attachment; filename="${name}"`,
    "content-length": String(head.size - from),
    "accept-ranges": "bytes",
    // A file's name holds its version, and a version is never given out twice.
    "cache-control": "public, max-age=31536000, immutable",
    ...(from > 0 ? { "content-range": `bytes ${from}-${head.size - 1}/${head.size}` } : {}),
  };
  const body = request.method === "HEAD" ? null : (await env.RELEASES.get(`files/${name}`, { range: { offset: from } }))?.body;
  return body === undefined ? plain(404, "Not found") : new Response(body, { status: from > 0 ? 206 : 200, headers });
}

// Delia's one server (docs/operations/hosting.md): the website of `public/`, and under /updates the update server of
// `tools/updates/worker.js`, with /download beside it for a person's browser. It keeps nothing about who asks.
import updates from "../tools/updates/worker.js";

const UPDATES = "/updates";

/** What the update server answers to `path`; it knows nothing of the folder it is served under. */
async function fromUpdates(request, env, path) {
  const answer = await updates.fetch(new Request(new URL(path, request.url), request), env);
  const location = answer.headers.get("location");
  if (location === null) {
    return answer;
  }
  const headers = new Headers(answer.headers);
  headers.set("location", UPDATES + location);
  return new Response(null, { status: answer.status, headers });
}

/** The Windows version the page offers: the newest given out, or null when the owner offers none or it cannot be read. */
export async function offered(env) {
  if (env.OFFER_DOWNLOAD !== "yes") {
    return null;
  }
  try {
    const { version } = JSON.parse((await (await env.RELEASES.get("latest.json")).json()).release);
    return /^\d+\.\d+\.\d+$/.test(version) ? version : null;
  } catch {
    return null;
  }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname.startsWith(`${UPDATES}/`)) {
      return fromUpdates(request, env, url.pathname.slice(UPDATES.length));
    }
    if (url.pathname === "/download" || url.pathname.startsWith("/download/")) {
      return fromUpdates(request, env, url.pathname);
    }
    if (url.pathname !== "/") {
      return env.ASSETS.fetch(request);
    }
    // The page changes with the version, which the file's own ETag does not know, so no copy of it is ever "not modified".
    const asked = new Request(url, { method: request.method });
    const [page, version] = await Promise.all([env.ASSETS.fetch(asked), offered(env)]);
    const headers = new Headers(page.headers);
    headers.delete("etag");
    headers.set("cache-control", "no-cache");
    const rewriter = new HTMLRewriter()
      .on('meta[property="og:image"]', { element: (e) => void e.setAttribute("content", `${url.origin}/og.png`) })
      .on("head", { element: (e) => void e.append(`<link rel="canonical" href="${url.origin}/">`, { html: true }) });
    if (version !== null) {
      rewriter
        .on("[data-released]", { element: (e) => void e.removeAttribute("hidden") })
        .on("[data-unreleased]", { element: (e) => void e.remove() })
        .on("[data-version]", { element: (e) => void e.setInnerContent(version) });
    }
    return rewriter.transform(new Response(page.body, { status: page.status, headers }));
  },
};

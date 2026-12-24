// Delia's website (docs/operations/site.md): the static page of `public/`, and the newest installer from the update server
// when the `UPDATES` binding names it. Without that binding the page offers no download. It keeps nothing about who asks.

/** The newest Windows version the update server gives out, or null when there is none or it cannot be read. */
export async function newest(env) {
  try {
    const answer = await env.UPDATES.fetch("https://updates/latest.json");
    const { version } = JSON.parse((await answer.json()).release);
    return answer.ok && /^\d+\.\d+\.\d+$/.test(version) ? version : null;
  } catch {
    return null;
  }
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/download" || url.pathname.startsWith("/files/")) {
      return env.UPDATES === undefined ? new Response("Not found", { status: 404 }) : env.UPDATES.fetch(request);
    }
    if (url.pathname !== "/") {
      return env.ASSETS.fetch(request);
    }
    // The page changes with the version, which the file's own ETag does not know, so no copy of it is ever "not modified".
    const asked = new Request(url, { method: request.method });
    const [page, version] = await Promise.all([env.ASSETS.fetch(asked), newest(env)]);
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

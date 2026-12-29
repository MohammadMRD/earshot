// Built by precache.mjs: every file of dist/ and a version from their contents. An update installs whole, beside the
// running shell, and takes over once old tabs are closed. Language packs live in another cache and are never touched.
const prefix = "tinyasr-shell:" + self.registration.scope + ":";
const version = prefix + "dev";
const shell = [];

self.oninstall = event => event.waitUntil((async () => {
  const cache = await caches.open(version);
  const requests = shell.map(([path, integrity]) => new Request(path, { cache: "reload", integrity }));
  // Verify the directory entry point as well. A fallback page can arrive with status 200.
  const index = requests.find(request => request.url === new URL("index.html", self.registration.scope).href);
  if (index) requests.push(new Request(self.registration.scope, { cache: "reload", integrity: index.integrity }));
  // addAll is atomic. Fetch integrity checks the decoded response before anything enters the cache.
  await cache.addAll(requests);
})());

self.onactivate = event => event.waitUntil((async () => {
  const names = await caches.keys();
  await Promise.all(names.filter(n => n.startsWith(prefix) && n !== version).map(n => caches.delete(n)));
  await self.clients.claim();
})());

// Threaded wasm needs a cross-origin isolated page, which many static hosts cannot ask for.
function isolated(response) {
  if (!response.status) return response;  // opaque redirect: must reach the browser as it is
  const headers = new Headers(response.headers);
  headers.set("Cross-Origin-Opener-Policy", "same-origin");
  headers.set("Cross-Origin-Embedder-Policy", "require-corp");
  headers.set("Cross-Origin-Resource-Policy", "same-origin");
  return new Response(response.body, { status: response.status, statusText: response.statusText, headers });
}

self.onfetch = event => {
  const req = event.request, scope = self.registration.scope;
  if (!shell.length) return;  // vite dev server: nothing is cached
  if (req.method !== "GET" || !req.url.startsWith(scope)) return;
  event.respondWith((async () => {
    const cache = await caches.open(version);
    // a host's Vary header (Accept, Accept-Encoding) must not hide a file that is in the cache
    const options = { ignoreSearch: true, ignoreVary: true };
    const home = req.url.split(/[?#]/)[0] === scope;
    const response = await cache.match(home ? new URL("index.html", scope).href : req, options);
    return isolated(response || await fetch(req));
  })());
};

import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, resolve, sep } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const dist = fileURLToPath(new URL("./dist/", import.meta.url));
const types = {
  ".js": "text/javascript", ".css": "text/css", ".html": "text/html",
  ".webmanifest": "application/manifest+json", ".png": "image/png",
  ".woff2": "font/woff2", ".txt": "text/plain; charset=utf-8", ".wasm": "application/wasm", ".gz": "application/gzip"
};

export function staticServer(dir = dist) {
  const root = resolve(dir) + sep;
  return createServer(async (req, res) => {
    try {
      const url = new URL(req.url, "http://localhost");
      const path = resolve(root, "." + decodeURIComponent(url.pathname === "/" ? "/index.html" : url.pathname));
      if (!path.startsWith(root) || path.endsWith(sep)) throw Error();
      const data = await readFile(path);
      res.writeHead(200, {
        "Content-Type": types[extname(path)] || "text/plain",
        "Cross-Origin-Opener-Policy": "same-origin",
        "Cross-Origin-Embedder-Policy": "require-corp",
        "Cross-Origin-Resource-Policy": "same-origin",
        "Cache-Control": "no-cache"
      }).end(data);
    } catch {
      res.writeHead(404).end();
    }
  });
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const port = Number(process.env.PORT ?? 8080);
  staticServer().listen(port, "127.0.0.1", () => console.log(`http://127.0.0.1:${port}/`));
}

// Writes the list of files to cache, and a version made from their contents, into the built service worker.
import { createHash } from "node:crypto";
import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { gunzipSync } from "node:zlib";

export function stampServiceWorker(dir) {
  const files = readdirSync(dir, { recursive: true, withFileTypes: true })
    .filter(f => f.isFile() && !f.name.startsWith("."))
    .map(f => join(f.parentPath, f.name).slice(join(dir, "/").length).replaceAll("\\", "/"))
    .filter(f => f !== "sw.js").sort();
  const sw = join(dir, "sw.js"), hash = createHash("sha256"), code = readFileSync(sw, "utf8");
  const sri = bytes => "sha256-" + createHash("sha256").update(bytes).digest("base64");
  const shell = files.map(file => {
    const bytes = readFileSync(join(dir, file));
    // Some hosts serve the checked-in gzip as Content-Encoding: gzip. Fetch verifies decoded bytes.
    const integrity = file.endsWith(".gz") ? sri(bytes) + " " + sri(gunzipSync(bytes)) : sri(bytes);
    return [file, integrity];
  });
  hash.update(JSON.stringify(shell));
  // the worker's own logic is part of the version too
  hash.update(code.replace(/^const (version|shell) = .*$/gm, ""));
  const version = hash.digest("hex").slice(0, 16);
  const out = code
    .replace(/^const version = .*$/m, () => `const version = prefix + ${JSON.stringify(version)};`)
    .replace(/^const shell = .*$/m, () => `const shell = ${JSON.stringify(shell)};`);
  if (!out.includes(version) || !out.includes('"index.html"')) throw Error("sw.js lost its version or shell line");
  writeFileSync(sw, out);
  return { version, files };
}

// Shared by the tests of the built app: a plain static host under /demo/, a browser, and a cached language pack.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync } from "node:fs";
import { resolve } from "node:path";
import { chromium } from "playwright-core";
import { BASE, MODELS } from "../public/packs.js";
import { staticServer } from "../serve.mjs";

assert.ok(existsSync("dist/sw.js"), "run npm run build first");
mkdirSync(".cache", { recursive: true });
export const model = MODELS[0], packUrl = BASE + model.file + ".gz", pack = ".cache/" + model.file + ".gz";
if (!existsSync(pack)) execFileSync("curl", ["-fsSL", "--retry", "2", packUrl, "-o", pack]);
assert.equal(createHash("sha256").update(readFileSync(pack)).digest("hex"), model.sha256);
export const voice = resolve(".cache/voice.wav");
if (!existsSync(voice)) {
  execFileSync("say", ["-v", "Samantha", "-r", "145", "-o", ".cache/voice.aiff",
    "Hello world. This is a test of speech recognition. The weather is beautiful today."]);
  execFileSync("afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", ".cache/voice.aiff", voice]);
}
export const mic = ["--use-fake-ui-for-media-stream", "--use-fake-device-for-media-stream", "--use-file-for-fake-audio-capture=" + voice];

/** Like GitHub Pages: a subpath, no isolation headers. `host.root` can be swapped to publish another build. */
export async function host(t, { root, headers = {}, port = 0 } = {}) {
  const h = { root };
  const server = (await import("node:http")).createServer((req, res) => {
    if (!req.url.startsWith("/demo/")) return res.writeHead(404).end();
    req.url = req.url.slice(5);
    const write = res.writeHead;
    res.writeHead = (status, all = {}) => write.call(res, status, { ...Object.fromEntries(Object.entries(all).filter(([k]) => !k.startsWith("Cross-Origin"))), ...headers });
    staticServer(h.root).emit("request", req, res);
  });
  await new Promise(r => server.listen(port, "127.0.0.1", r));
  h.stop = () => new Promise(r => { server.close(r); server.closeAllConnections(); });
  t.after(() => h.stop());
  h.home = `http://127.0.0.1:${server.address().port}/demo/`;
  return h;
}
/** Serve the pack from disk in place of huggingface.co. */
export const servePack = context => context.route(packUrl, route => route.fulfill({ path: pack, headers: { "Access-Control-Allow-Origin": "*" } }));
export const launch = (args = mic) => chromium.launch({ channel: "chrome", args });
export const status = (page, text) => page.waitForFunction(t => document.querySelector("#offline")?.textContent === t, text);
export async function installFirst(page) {
  await page.click("#first-download");
  await page.waitForSelector("#rec");
  await status(page, "Ready for offline use");
}
export { chromium };

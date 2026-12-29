import { existsSync, readdirSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";
import { defineConfig, type Plugin } from "vite";
// @ts-ignore plain JS, shared with the tests
import { stampServiceWorker } from "./precache.mjs";

const precache = (): Plugin => ({
  name: "precache", apply: "build",
  closeBundle: { order: "post", sequential: true, handler() {
    const { version, files } = stampServiceWorker("dist");
    console.log(`service worker ${version}: ${files.length} files`);
  } },
});
// licenses.txt: the license text of every package that ends up in the bundle. An unknown license stops the build.
const ALLOWED = ["MIT", "ISC", "0BSD", "Apache-2.0", "BSD-3-Clause", "OFL-1.1"];
const CSS_ONLY = ["tailwindcss", "tw-animate-css", "@fontsource-variable/onest", "@fontsource-variable/vazirmatn"];
const licenses = (): Plugin => ({
  name: "licenses", apply: "build",
  generateBundle(_, bundle) {
    const names = new Set(CSS_ONLY);
    for (const c of Object.values(bundle)) if (c.type === "chunk") for (const id of c.moduleIds) {
      const m = id.replaceAll("\\", "/").match(/^.*\/node_modules\/((?:@[^/]+\/)?[^/]+)\//);
      if (m) names.add(m[1]);
    }
    let out = readFileSync("src/components/ui/LICENSES.txt", "utf8");
    for (const name of [...names].sort()) {
      const dir = `node_modules/${name}/`, pkg = JSON.parse(readFileSync(dir + "package.json", "utf8"));
      if (!ALLOWED.includes(pkg.license)) throw Error(`${name}: license ${pkg.license} is not on the list`);
      const file = existsSync(dir) && readdirSync(dir).find(f => /^licen[sc]e/i.test(f));
      out += `\n${"-".repeat(80)}\n${name} ${pkg.version} (${pkg.license})\n\n${file ? readFileSync(dir + file, "utf8").trim() : `No license file in the package. ${pkg.repository?.url ?? pkg.homepage ?? ""}`}\n`;
      this.info(`${name} ${pkg.version} ${pkg.license}${file ? "" : " (no license file)"}`);
    }
    this.emitFile({ type: "asset", fileName: "licenses.txt", source: out });
  },
});
// vite dev injects inline scripts and styles, which the policy rightly forbids
const devWithoutCSP = (): Plugin => ({ name: "dev-csp", apply: "serve", transformIndexHtml: html => html.replace(/<meta http-equiv="Content-Security-Policy".*?>\n/, "") });

export default defineConfig({
  base: "./",
  plugins: [react(), tailwindcss(), devWithoutCSP(), licenses(), precache()],
  resolve: { alias: { "@": fileURLToPath(new URL("./src", import.meta.url)) } },
  build: { assetsInlineLimit: 0, modulePreload: { polyfill: false }, chunkSizeWarningLimit: 700 },
});

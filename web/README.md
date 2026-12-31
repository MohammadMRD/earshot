# Earshot for the web

Earshot is a static web app: speech to text in the browser, with no connection once the app and one language pack are installed. Microphone and file audio stay on the device.

```sh
npm install
npm run build   # type check, bundle to dist/, list and hash every file into dist/sw.js
npm start       # http://127.0.0.1:8080/
```

Node.js 22.12 or newer. `npm run dev` starts Vite with hot reload; it has no offline shell and no content security policy.

- `src/` is the interface: React, Tailwind, shadcn/ui and Motion. State and actions live in `src/lib/app.ts`, stored transcripts in `store.ts`. `src/components/` has the open transcript (`transcript.tsx`), the list with renaming and deleting (`history.tsx`), and the record control (`dock.tsx`, `sound-string.tsx`).
- `public/` is copied as it is: `engine.js`, `packs.js`, `workers/` and `vendor/` load each other by relative URL and are not bundled. `theme.js` sets light or dark before the first paint.

Deploy the contents of `dist/` to any HTTPS static host, including a GitHub Pages subdirectory. Serve JS, WASM and gzip files with their normal MIME types. Use the directory URL with a trailing slash. The service worker adds isolation headers for threaded WASM, which may cause one initial reload. Browsers without shared memory use a single thread.

`precache.mjs` writes the file list and a version, a hash of all file contents, into `dist/sw.js`, so there is nothing to bump. A new build installs whole next to the running one and takes over once old tabs are closed. Verified gzip packs live in a separate Cache Storage cache and survive updates. Once the shell and packs are installed, reopening, dictation and file recognition work offline. Auto-detection only selects installed packs and supports fewer languages than manual selection. The legacy English/Persian pack supplements the 37 models in the web demo.

Transcripts are stored in IndexedDB, one record each. Recordings stay in memory until the page closes. Storage can be evicted, especially on iOS. Add to Home Screen before downloading packs on iOS and avoid clearing site data. Pause lets go of the microphone and stores the text; Resume asks for the microphone again. Hiding the tab or losing the microphone stops a recording, but not a paused one, and 30 recorded minutes is the limit. File formats depend on browser audio decoding and long recordings need enough RAM.

On macOS with Google Chrome installed, run `npm run build`, then `npm test`, which tests `dist/`. Tests use `say`, `afconvert`, real WASM, and a verified English/Russian/Ukrainian pack cached in `.cache/`. Chrome tests run with simulated microphone input and stop the HTTP server before offline recognition.

## Source and license

[GPL-3.0](public/vendor/LICENSE) · [Upstream additional permission](public/vendor/LICENSE-EXCEPTION.md). Engine and workers adapted from [dkaraush/tinyasr at 8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0](https://github.com/dkaraush/tinyasr/tree/8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0), including [WASM build source](https://github.com/dkaraush/tinyasr/blob/8bdecc4d2bdd3eb53f3c7961372f8b102ea86dd0/web/build.sh). [TelegramMessenger/TinyASR models at fd84d0d9d53869464859e521b7e783ddae89f056](https://huggingface.co/TelegramMessenger/TinyASR/tree/fd84d0d9d53869464859e521b7e783ddae89f056/models).

### Third-party parts of the interface

The build writes the license text of every bundled package to `dist/licenses.txt` and fails on a license outside its list.

| Part | License |
| --- | --- |
| [React, React DOM, scheduler](https://github.com/facebook/react) | MIT |
| [Motion](https://github.com/motiondivision/motion) | MIT |
| [Radix Primitives](https://github.com/radix-ui/primitives), with Floating UI, react-remove-scroll, react-remove-scroll-bar, react-style-singleton, use-sidecar, use-callback-ref, get-nonce | MIT |
| [shadcn/ui](https://github.com/shadcn-ui/ui) components and [cn](https://github.com/shadcn-ui/cn) | MIT |
| [Tailwind CSS](https://github.com/tailwindlabs/tailwindcss), tw-animate-css, clsx | MIT |
| [Lucide](https://github.com/lucide-icons/lucide) icons | ISC, plus MIT for Feather-derived icons |
| [class-variance-authority](https://github.com/joe-bell/cva) | Apache-2.0 |
| tslib | 0BSD |
| [Onest](https://fontsource.org/fonts/onest) and [Vazirmatn](https://fontsource.org/fonts/vazirmatn) fonts | OFL-1.1 |

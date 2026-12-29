# How Earshot works

Both apps use the same engine, [tinyasr](https://github.com/dkaraush/tinyasr) at commit `8bdecc4`, and the same language packs, pinned to one revision of [TelegramMessenger/TinyASR](https://huggingface.co/TelegramMessenger/TinyASR). `web/public/packs.js` is the single list of packs with sizes and SHA-256 hashes; the Mac build generates its own list from it.

```mermaid
flowchart LR
  mic[Microphone] --> pcm[16 kHz mono]
  file[Audio or video file] --> pcm
  tap[Sound of a call, Mac only] --> pcm
  pcm --> vad[Silero VAD] --> asr[tinyasr] --> text[Live words] --> final[Final text and paragraphs]
  pcm -. automatic language .-> lid[tinylid] -. picks the pack .-> asr
```

## Web

- **Engine.** `public/engine.js` is the whole interface to recognition. It runs the WebAssembly builds in workers, picks relaxed SIMD and threads where the browser has them, and falls back to one thread.
- **Offline.** `precache.mjs` writes every built file with its hash into the service worker. An update is checked whole before it replaces the running version, and takes over once old tabs are closed. Language packs live in a separate cache, so updates never remove them.
- **Threads on static hosts.** WebAssembly threads need cross-origin isolation headers. GitHub Pages cannot send them, so the service worker adds them, which costs one reload on the first visit.
- **Interface.** React with a small store in `src/lib/app.ts`. The sound string is drawn on a canvas outside React.

## Mac

- **Capture.** `Devices.swift` reads the microphone and a Core Audio process tap on the chosen app and its helper processes. The audio callback only copies into a ring buffer. The call itself is not changed.
- **Tracks.** `Tracks.swift` puts both sides on one clock and writes them to disk as they arrive, so a crash leaves playable files.
- **Recognition.** `Engine.swift` reads behind the writer. If it falls behind, text comes later, but no audio is lost.
- **Interface.** `API.swift` is the line between the core and the SwiftUI app. `--fake` starts the app with a scripted core for development.
- **Dictation.** `Dictation.swift` holds the shortcuts, the floating panel, and lending and restoring the clipboard.

More detail and the known limits are in [web/README.md](../web/README.md) and [mac/README.md](../mac/README.md).

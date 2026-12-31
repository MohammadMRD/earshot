# How Earshot works

All three apps use the same engine, [tinyasr](https://github.com/dkaraush/tinyasr) at commit `8bdecc4`, and the same language packs, pinned to one revision of [TelegramMessenger/TinyASR](https://huggingface.co/TelegramMessenger/TinyASR). `web/public/packs.js` is the single list of packs with sizes and SHA-256 hashes; the Mac and Android builds generate their own lists from it.

```mermaid
flowchart LR
  mic[Microphone] --> pcm[16 kHz mono]
  file[Audio or video file] --> pcm
  tap[Sound of a call, Mac only] --> pcm
  pcm --> vad[Silero VAD] --> asr[tinyasr] --> text[Live words] --> final[Final text and paragraphs]
  pcm -. automatic language .-> lid[tinylid] -. picks the pack .-> asr
```

## Pause

In all three apps, Pause closes the sound inputs, lets the recognizer finish the words said so far, and saves the text. For that moment the key says Pausing, and Resume waits until all of it is done. Then it says Resuming until the inputs are open. If they do not open, for example because the microphone is gone, the recording stays paused with a message and can be resumed later or finished. Everything goes on in the same transcript and the same audio file (one for each side of a call on the Mac), and the clock, word times and playback count recorded time only. The pause itself is stored as a time beside the words, so it is drawn in the transcript but never copied, exported or searched. If the app ends during a pause, everything up to it is kept as a normal transcript.

## Marks

A marked moment on the Mac is, like a pause, a recorded time stored beside the words, saved at the press. The transcript draws it in the margin beside the word being said then, so a mark can be there before its words are, and it never becomes part of the text.

## Mac

- **Capture.** `Devices.swift` and `Capture.swift` read the microphone and a Core Audio process tap on the chosen app and its helper processes. The audio callback only copies into a ring buffer. The call itself is not changed.
- **Tracks.** `Tracks.swift` puts both sides on one clock and writes them to disk as they arrive, so a crash leaves playable files.
- **Recognition.** `Engine.swift` reads behind the writer. If it falls behind, text comes later, but no audio is lost. `LanguageWatch.swift` notices when a side speaks another language.
- **Interface.** `API.swift` is the line between the core and the SwiftUI app. `--fake` starts the app with a scripted core for development.
- **Recording status.** `Bar.swift` samples sound levels for both the menu bar and the Dock. `Model.swift` chooses one notice and its actions for the window, menu and non-activating card. `Transcript.swift` follows incoming words or holds the reader’s place by speaker and time.
- **Dictation.** `Dictation.swift` handles shortcuts and the floating panel. `LiveText.swift` updates the same field through Accessibility as you speak. If live editing is unavailable, `Dictation.swift` pastes the finished text or copies it for you.
- **Offer to record.** `CallWatch.swift` reads from Core Audio which call apps and browsers use the microphone and play sound at the same time. It exists only while the setting is on, opens no device and needs no permission. `Model.swift` turns a call into a question on the card, which gives way to any warning; only a press on Record starts anything.
- **AI apps.** `MCP.swift` is a read-only server of the Model Context Protocol. An AI app starts the app's own binary with `--mcp` and talks to it over standard input and output; there is no port, and the process never becomes an app. It reads the saved transcripts, so it works without the app running. What the files do not say, it takes from `status`, which counts only while the running app holds its lock on it. Transcript text stands between two lines with a random code and in lines of its own, so that nothing said in a call can pass for a line of Earshot's.
- **Look.** On macOS 26 the header and controls are glass over the transcript; older systems, and Reduce Transparency or Increase Contrast, get a solid look (`Theme.swift`).

## Android

- **Engine.** `core/Native.kt` and `jni.c` call the same C interface as the Mac app, built for arm64, 32-bit ARM and x86-64.
- **Recording.** `Record.kt` writes to disk first and `Decoder.kt` reads behind it, so a slow phone delays text but loses no sound. A foreground service keeps it going with the screen off.
- **Dictation.** `VoiceKeyboard.kt` is an input method, `FloatingButton.kt` an accessibility service. `LiveText.kt` writes the words at the cursor and corrects them there; before it removes anything, it checks that its own text is still in place, and it does not write into a field that does not tell what is selected. Android 13 and later offer the service an input connection; before that it sets the text of the field.

## Web

- **Engine.** `public/engine.js` is the whole interface to recognition. It runs the WebAssembly builds in workers, picks relaxed SIMD and threads where the browser has them, and falls back to one thread.
- **Offline.** `precache.mjs` writes every built file with its hash into the service worker. An update is checked whole before it replaces the running version, and takes over once old tabs are closed. Language packs live in a separate cache, so updates never remove them.
- **Threads on static hosts.** WebAssembly threads need cross-origin isolation headers. GitHub Pages cannot send them, so the service worker adds them, which costs one reload on the first visit.
- **Transcripts.** `src/lib/store.ts` keeps one IndexedDB record per transcript, written at the first words and then every second. No write puts a whole record over a stored one: text gives way only to a later snapshot of it, and only renaming changes a name. A page that closes leaves its last snapshot in `localStorage`; it is merged by the same rule once the lock of that tab is free, by any open tab or at the next start. The snapshot says whether the transcript was already in the database; if it was and is missing now, it was deleted and stays deleted. Recordings are held in memory only.
- **Interface.** React with a small store in `src/lib/app.ts`. The page shows one transcript; the others are in a list, by day. The sound string is drawn on a canvas outside React.

More detail and the known limits are in [mac/README.md](../mac/README.md) and [web/README.md](../web/README.md).

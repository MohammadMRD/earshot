# Earshot for Mac

Transcribes calls in any app, dictation and files on this Mac. Your microphone is **Me**, the call's sound is **Others**.

## While recording

The menu bar shows Earshot's ear, on red while it records; the key inside it grows with the sound. Its menu shows the elapsed time.
Pause, beside the record key, in the menus or with Command-Shift-P, closes the microphone and the call's sound until you resume:
nothing is heard, the time stands still, and the transcript goes on afterwards with a line where the pause was.
The line is not in copied or exported text. Finish ends the recording; a finished one cannot be resumed.
The key says Pausing until the last words are written and saved, and Resuming until the microphone and the call are open again.
If one of them cannot be opened, the recording stays paused and Earshot says why. If the microphone is
missing in a call, mute it and resume to record only the call.
In the Dock, the orange key inside the ear grows as the sound gets louder. With Reduce Motion on, the Dock keeps a still red dot.

Choose a call app and use the microphone button beside it to decide whether Earshot records your side. Earshot remembers this
choice. Starting with your microphone off skips microphone access. During a call, use the microphone button below, the menu bar
or Command-Shift-M to change it for this recording only. This affects Earshot alone: people in the call still hear you, and
dictation in another app works as usual.

Click the transcript title to rename it, even while recording. Return saves and Escape cancels. Clear the name to restore
the automatic title. After a recording, choose New or press Command-N to return to the start screen. You can also press the
record key to start another recording directly. The previous transcript stays in Transcripts.

Scroll up to read earlier words. A dot on the down arrow means more words have arrived. Click the arrow, press Command-Down or
scroll to the end to follow again. This also works while a file is being transcribed.

When Earshot needs you, look for an amber exclamation mark. The window and menu have the same choices as the card that appears
when you work in another app. After five minutes without words, Earshot asks whether to keep recording. Keep Recording gives you
another fifteen quiet minutes. Silence alone never stops a recording.

If the spoken language changes, you can switch just that side of the call, downloading the pack first if needed. This leaves your
language setting for future recordings alone.

## Offer to record

Off until you turn on “Offer to record calls” under Settings, General. Then, when a call app or a browser uses the microphone and
plays sound for five seconds, a card asks whether to record it. Record starts the normal recording with that app as the source, in
the language shown on the card. Nothing starts by itself. The card leaves after 30 seconds, or when the call ends. While the call
goes on, the menu bar has “Record Zoom Call”. “Never for This App” can be taken back in Settings.

Earshot asks for Teams, Zoom, Slack, FaceTime, WhatsApp, Telegram, Discord, Webex, Signal, Mattermost and the common browsers. In a
browser it can be wrong: music in one tab and voice typing in another look like a call. The preview before you join may already
bring the question. If an app joins with the microphone closed, the question comes when you first unmute. FaceTime plays through a
part of macOS, so all sound on the Mac is recorded then, and the card says so.

## Marks

Press Mark beside the record key, “Mark This Moment” in the menu bar, or Control-Option-Command-M in any app to mark a moment as
important, also in a pause. Earshot takes this shortcut from other apps only while it records; change it under Settings, General.
The menu bar icon shows a flag for a moment, and when you work in another app a small card says the time. There is no sound, because
it could be recorded. The card can be seen by others if you share your whole screen.

A mark is a flag in the margin beside what was being said. Click it to listen from five seconds before. The flag button above the
transcript, or Command-Option-Down and Command-Option-Up, goes from mark to mark. Remove one with a right click or in the Recording
menu; Command-Z brings it back. Copied text has no marks. A saved text file lists their times in its head, because whoever works
with the text wants to find them, and leaves the words as they were spoken. AI apps that may read transcripts see the marks.

## Dictation

Off until you turn it on under Settings, Dictation, where the shortcuts can also be changed. Hold to talk (Control-Option-Space)
writes into the field that has the keyboard when you press. Hands-free (Control-Option-D, again to finish) writes into the field
that has the keyboard when the first word comes, so you can press first and click afterwards. After the first word the field
stays. Where Earshot cannot write safely, it copies the text and says why.

## AI apps

Under Settings, AI apps, you can let AI apps on this Mac read your transcripts, for example Claude Desktop, Claude Code, Codex or
Cursor. It is off at first. Earshot itself stays offline, but an AI app may send the text it reads to its company.

Settings has a button for each app that copies the setup:

    claude mcp add --scope user earshot -- '/Applications/Earshot.app/Contents/MacOS/Earshot' --mcp
    codex mcp add earshot -- '/Applications/Earshot.app/Contents/MacOS/Earshot' --mcp

Other apps take the same as JSON; for Claude Desktop it belongs into `claude_desktop_config.json` (Settings, Developer, Edit
Config). Keep Earshot in Applications: the setup names the place of the app.

Then ask, for example, “What did I miss in the last 5 minutes?” or “Where did we talk about the budget?”. The AI app has three
tools: list, search and read. They work whether or not Earshot is open. A recording that is running can be read as well; a
sentence is there about a second after it ends. The tools can change nothing, and they never give out audio or file paths.

Mark a transcript as private in its menu, also while it is being recorded, and these tools treat it as if it did not exist.
This binds only Earshot's own tools: an AI app that may read all files of your account can open the transcript files itself.

Transcripts are other people's words, and somebody could say or write something meant for the AI. Earshot marks the text as
untrusted, but look at what an AI app wants to do before you allow it.

## Look

Settings has System, Light and Dark. Glass needs macOS 26; older systems, Reduce Transparency and Increase Contrast get a solid
window.

## Build

Needs the Xcode Command Line Tools, Node.js and [Rust](https://rustup.rs), from your `PATH` or in `.toolchain/`. Xcode itself is not needed with the
macOS 26.5 SDK; with a newer SDK, SwiftUI needs the macro plugin that ships only with Xcode. `EARSHOT_SDK` names another SDK.

    ./build.sh         # build/Earshot.app, signed ad hoc
    ./build.sh dmg     # build/Earshot-<version>.dmg, for a release
    ./build.sh core    # the EarshotCore module only
    ./build.sh test    # all tests, about 2 minutes
    Tests/run.sh call  # one test, after build.sh test

Runs on Apple silicon with macOS 15 or later. The list of language packs (names, sizes, SHA-256, address) is generated from
`../web/public/packs.js` at each build, and the small models come from `../web/public/vendor/`.

The first test run downloads two language packs (69 MB) to `../web/.cache/`. `EARSHOT_CLIP`, `EARSHOT_EN_CLIP`, `EARSHOT_EN_PACK` and
`EARSHOT_FA_PACK` name other files. The tap test records only a player that it starts and mutes itself. No test opens the microphone.

For interface checks, run `build/Earshot.app/Contents/MacOS/Earshot --fake --check`. Add `--shots=<folder>` with an existing
folder to save pictures of the recording indicators, messages and transcript. Use `--fake --measure` to sample CPU use.

## Permissions

- **Microphone**, asked for at the first recording.
- **Accessibility**, only for dictation: to write at the cursor. Without it the text is copied.
- **System Audio Recording**, asked for at the first call recording. Capture waits until you answer.

macOS ties both to this exact build, because an ad-hoc signature has no identity behind it. After a rebuild it asks again. If a
switch is on in System Settings but only silence arrives, remove Earshot from the list there and allow it anew. The tap test
is rebuilt, and asks again, only when `Devices.swift` or `TapTest.swift` changed.

## How it works

- `Devices.swift` reads the microphone and a Core Audio process tap. The audio thread only copies into a ring with room for 21 s. The call stays audible and unchanged, and no voice
  processing is used. An app's helper processes join and leave the running tap. A new device, another sample rate or waking up reopens it.
- `Tracks.swift` puts both sides on one clock, fills gaps with silence and writes 16 kHz, 16-bit CAF files to
  `~/Library/Application Support/Earshot/Recordings/<id>/`. They can be played even if the app is killed. A file named
  `open` marks a recording that was not finished; delete the folder to discard it.
- `Engine.swift` reads behind the writer. A slow engine delays text and never loses audio. Every 15 minutes a new engine session
  takes over in a pause, and hears again everything after the last finished word.
- If a side delivers nothing for four seconds after the start, the recording begins with the other one and a warning.
- `hold()` cuts the recording at the press. `pause()` closes the devices and returns the files once the words said so far are
  written. `resume()` opens the devices for the cut it was pressed for, or records nothing if they fail; it moves each track's
  time origin on by the length of the pause, so the files, word times and the app's clock count recorded time only.
- `stop()` waits up to 30 seconds for the text to catch up. If that is not enough, the last `.behind` stays above 0; transcribe the
  returned files to complete the text.
- Models stay loaded for ten minutes after their last use, so the next recording has text sooner.

- `CallWatch.swift` asks Core Audio which listed apps have the microphone and sound running. It opens no device. macOS does not
  announce every change, so it looks every three seconds while a listed app uses sound, and otherwise only when something changes.
- `MCP.swift` serves AI apps. `Earshot --mcp`, started by the AI app, speaks the Model Context Protocol over standard input and
  output, for the versions 2024-11-05 to 2026-07-28. It reads the saved transcripts and never becomes an app. The switch is read
  for each request. A file named `status`, locked by the running app, tells it which recording is going on and which deleted
  transcripts still wait for their Undo.

## Limits

- Each side takes 115 MB an hour.
- Sound of the call that reaches the microphone through speakers is transcribed on both sides. Use headphones.
- Time stands still in a recording while the Mac sleeps.
- Live recognition of nonstop speech runs at about four times real time for each side, files at about forty times. After an engine error the
  text of up to the last 20 minutes is made again.
- Automatic detection chooses a language once for each side, from the first minute after speech begins.
- Whether system audio is allowed is asked through a private macOS function (`TCCAccessPreflight`), and helper processes are
  matched to apps through another (`responsibility_get_pid_responsible_for_pid`), because there is no public one. Without them
  Earshot falls back to a hint after ten seconds of silence while an app plays, and to process parents, paths and bundle ids.
- The only network use is downloading language packs from huggingface.co and, once a day unless turned off in Settings, asking GitHub for the newest version.

## Licences

Earshot and [tinyasr](https://github.com/dkaraush/tinyasr) with its models: GPL-3.0-or-later, with tinyasr's additional permission for app stores (texts in
`Contents/Resources/Licenses`). tinyasr has no other dependencies. Fonts Onest and Vazirmatn: SIL Open Font License 1.1 (texts next to the fonts).

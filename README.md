<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.png">
    <img src="docs/images/hero-light.png" width="900" alt="Speech to text that stays with you. Earshot records a call on a Mac, with a browser and a phone recording beside it.">
  </picture>
</p>

<p align="center">
  <a href="https://github.com/MohammadMRD/earshot/releases"><b>Download for Mac and Android</b></a> ·
  <a href="https://mohammadmrd.github.io/earshot/"><b>Open the web app</b></a> ·
  <a href="docs/languages.md">Languages</a> ·
  <a href="docs/architecture.md">How it works</a>
</p>

<p align="center">
  <a href="https://github.com/MohammadMRD/earshot/actions/workflows/web.yml"><img src="https://github.com/MohammadMRD/earshot/actions/workflows/web.yml/badge.svg" alt="Web build"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-0d5a53" alt="License: GPL-3.0"></a>
</p>

Earshot turns speech into text on your own device. Download a language once, 30 to 40 MB, and it works without a connection. There is no account, and your audio is never uploaded.

It is built on [TinyASR](https://huggingface.co/TelegramMessenger/TinyASR), Telegram's open speech recognition models for 75 languages.

All three apps write live speech and audio or video files, can pause and resume, and list your transcripts by day, to search and rename. They follow the system's light or dark look, or the one you choose.

| | Mac | Android | Web |
| --- | --- | --- | --- |
| Calls, both sides apart | Yes | No | No |
| Dictation in other apps | Yes | Yes | No |
| Records when hidden | Yes | Yes | No |
| Keeps the audio | Until deleted | Until deleted | Until you close the page |
| Needs | Apple silicon, macOS 15 or later | Android 8 or later | Current browser, tested in Chrome |
| Get it | [DMG](https://github.com/MohammadMRD/earshot/releases) | [APK](https://github.com/MohammadMRD/earshot/releases/tag/v0.3.0) | [Open](https://mohammadmrd.github.io/earshot/) |

**Pause** lets go of the microphone and, on the Mac, of the call's sound. Nothing is heard until you resume, and it stays one transcript and one recording. The line “Paused at 0:11” is only on screen, not in text you copy or save. If the microphone is missing when you resume, Earshot stays paused and says why. A finished recording cannot be resumed; Record starts a new one.

## Mac

Earshot records your microphone as **Me** and the sound of the app you choose (Teams, Mattermost, a browser or any other) as **Others**, and writes the conversation as it happens. No bot joins the call.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/mac-paused-dark.webp">
    <img src="docs/images/mac-paused-light.webp" width="720" alt="A paused call on the Mac: turns labelled Me and Others, the line Paused at 0:11, and the keys Resume and Finish.">
  </picture>
</p>

The menu bar shows what Earshot is doing. While it records, the ear there and the Dock icon move with the sound.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/mac-menu-bar-dark.webp">
    <img src="docs/images/mac-menu-bar-light.webp" width="560" alt="The menu bar icon in six states: a plain ear when idle, a white ear on red while recording, crossed out when your microphone is off, on grey with two bars while paused, a microphone while dictating, and an exclamation mark on amber when Earshot needs you.">
  </picture>
</p>

Earshot tells you, on top of other apps, if somebody speaks another language, a side gives no sound or nobody has spoken for five minutes. <kbd>⌘</kbd><kbd>⇧</kbd><kbd>M</kbd> mutes your microphone for Earshot only; the people in the call still hear you.

**Dictation.** Turn it on under Settings. Hold <kbd>⌃</kbd><kbd>⌥</kbd><kbd>Space</kbd> and speak, or press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>D</kbd> to start and again to finish. Words appear at the cursor while you speak and are corrected there; in apps that do not allow this, they arrive when you finish. Cancel takes them back. If Earshot is not sure where the text belongs, it copies it instead. It never presses Return.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/mac-dictation-dark.webp">
    <img src="docs/images/mac-dictation-light.webp" width="420" alt="The floating dictation panel with live words, the time, Cancel and Finish.">
  </picture>
</p>

**Offer to record.** If you turn it on under Settings, Earshot notices when a call begins and asks whether to record it. It never starts by itself and hears nothing before you say yes.

**Marks.** Press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>M</kbd> in any app during a recording to mark a moment as important, without typing anything. Later you go from mark to mark and listen from a few seconds before.

**AI apps.** If you turn it on in Settings, under AI apps, then apps on your Mac, such as Claude or Codex, can list, search and read your transcripts, also the call that is running: “What did I miss in the last 5 minutes?” They can change nothing, and transcripts you mark as private stay hidden. Earshot stays offline, but an AI app may send the text it reads to its company. [How to connect one](mac/README.md#ai-apps).

### Install

1. Download the disk image from [releases](https://github.com/MohammadMRD/earshot/releases), open it and drag Earshot to Applications.
2. Open Earshot. macOS says it cannot check the app, because it is not notarized by Apple.
3. Go to **System Settings → Privacy & Security** and click **Open Anyway**.

After an update macOS asks for the permissions again. To build it yourself you need the Xcode Command Line Tools, Node.js and Rust:

```sh
git clone https://github.com/MohammadMRD/earshot.git
cd earshot/mac
./build.sh
open build/Earshot.app
```

[mac/README.md](mac/README.md) lists the permissions and the limits.

## Android

Earshot records with the screen off, and you can pause, resume or stop from the notification. It also reads audio and video files that you open or share with it.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/android-recording-dark.webp">
    <img src="docs/images/android-recording-light.webp" width="30%" alt="The Android app while recording, with the Stop and Pause keys and words that are not final yet in grey">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/android-transcripts-dark.webp">
    <img src="docs/images/android-transcripts-light.webp" width="30%" alt="Transcripts on Android, listed by day under a search field">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/android-keyboard-dark.webp">
    <img src="docs/images/android-keyboard-light.webp" width="30%" alt="The voice keyboard writing live words into the text field of another app">
  </picture>
</p>

**Dictation** into other apps works in two ways, both off until you turn them on under Settings → Dictation:

- **Voice keyboard.** Switch to it like any other keyboard, then tap or hold the key and speak.
- **Floating button.** It appears beside your own keyboard when a text field is active. It uses Android's accessibility service. Tap or hold the microphone, drag it anywhere, or tap the dots for the language and settings.

Words appear in the field while you speak. If you type in between, Earshot leaves your text alone and continues at the cursor. If it cannot write safely, it copies the text. Password fields are skipped.

### Install

Download the APK from [release 0.3.0](https://github.com/MohammadMRD/earshot/releases/tag/v0.3.0) on your phone, open it, and allow your browser to install apps when Android asks. If Android refuses the floating button, open **App info**, tap **⋮** and choose **Allow restricted settings**.

To build it yourself you need Java 17, Node.js, Rust and an accepted Android SDK licence. `android/setup.sh` fetches the other tools and builds the app.

## Web

**[Open the web app](https://mohammadmrd.github.io/earshot/)**, download a language, and install it from the browser menu if you like. After that it starts and works offline.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/web-recording-dark.webp">
    <img src="docs/images/web-recording-light.webp" width="720" alt="The web app recording again after a pause: live text, a line where the pause was, and the Stop and Pause keys.">
  </picture>
</p>
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/web-phone-list-dark.webp">
    <img src="docs/images/web-phone-list-light.webp" width="30%" alt="Transcripts on a phone, listed by day under a search field">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/web-phone-persian-dark.webp">
    <img src="docs/images/web-phone-persian-light.webp" width="30%" alt="A Persian transcript with an English word in it, set right to left">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/web-phone-languages-dark.webp">
    <img src="docs/images/web-phone-languages-light.webp" width="30%" alt="The list of languages with native names and sizes">
  </picture>
</p>

Tap a word to hear it; copy, share or save the text or the recording.

A recording stops after 30 minutes, or when the page is hidden unless it is paused. Its audio is gone when you close the page, so save what you need. On iPhone and iPad, add Earshot to the Home Screen before downloading a language, or the browser may clear its storage.

## What to expect

The apps are young and the Android one has been tested mostly on an Android 15 emulator, so please [report](https://github.com/MohammadMRD/earshot/issues) what goes wrong. The models are very small: quick, but they make mistakes and sometimes skip a phrase, so check important text against the audio. One recording has one main language. Many models, Persian among them, also understand English said in between.

> [!IMPORTANT]
> Ask everyone in a call before you record it. In many places the law requires it.

## Build and contribute

```
mac/      SwiftUI, Core Audio, the engine compiled natively
android/  Kotlin, Jetpack Compose, the same engine through JNI
web/      React, Tailwind, shadcn/ui, the engine as WebAssembly in workers
docs/     how it works, privacy, languages
```

The Mac and Android builds are described above. For the web:

```sh
cd web
npm ci
npm run build
npm start        # http://127.0.0.1:8080
```

See [CONTRIBUTING.md](CONTRIBUTING.md), [how it works](docs/architecture.md) and [privacy](docs/privacy.md). The pictures show the real interface with made-up text.

## Credits and license

Earshot is free software under the [GPL-3.0](LICENSE). The speech engine and models are [tinyasr](https://github.com/dkaraush/tinyasr) by dkaraush, published with [Telegram](https://huggingface.co/TelegramMessenger/TinyASR), under the GPL-3.0 with an [additional permission](web/public/vendor/LICENSE-EXCEPTION.md). Other parts and their licenses are listed in [mac/README.md](mac/README.md#licences) and [web/README.md](web/README.md#third-party-parts-of-the-interface).

Earshot is an independent project, not affiliated with Telegram, Microsoft or Mattermost.

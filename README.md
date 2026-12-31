<p align="center"><img src="docs/images/hero.png" alt="Earshot: speech to text that stays with you. A Mac window with a call transcript and a phone recording live."></p>

<p align="center">
  <a href="https://mohammadmrd.github.io/earshot/"><b>Open demo</b></a> ·
  <a href="https://github.com/MohammadMRD/earshot/releases"><b>Download for Mac and Android</b></a> ·
  <a href="docs/languages.md">Languages</a> ·
  <a href="docs/architecture.md">How it works</a>
</p>

<p align="center">
  <a href="https://github.com/MohammadMRD/earshot/actions/workflows/web.yml"><img src="https://github.com/MohammadMRD/earshot/actions/workflows/web.yml/badge.svg" alt="Web build"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-0d5a53" alt="License: GPL-3.0"></a>
</p>

Earshot turns speech into text on your own device. Download a language once, 30 to 40 MB, and it works without a connection. There is no account, and your audio is never uploaded.

It is built on [TinyASR](https://huggingface.co/TelegramMessenger/TinyASR), Telegram's open speech recognition models for 75 languages.

| | Web | Mac | Android |
| --- | --- | --- | --- |
| Live dictation and audio or video files | ✓ | ✓ | ✓ |
| Dictation into other apps | | ✓ | ✓ |
| Calls, with you and the others apart | | ✓ | |
| Keeps recording in the background | | ✓ | ✓ |
| Runs on | Browsers with WebAssembly SIMD, tested in Chrome | Apple silicon, macOS 15 or later | Android 8 or later |

## Web

**[Open demo →](https://mohammadmrd.github.io/earshot/)**

Open it, download a language, and install it from the browser menu if you like. After that it starts and works offline.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/web-recording-dark.png">
    <img src="docs/images/web-recording-light.png" width="720" alt="The web app shows live text above the waveform and stop button.">
  </picture>
</p>
<p align="center">
  <img src="docs/images/phone-recording-dark.png" width="220" alt="Live recording on a phone">
  <img src="docs/images/phone-persian-light.png" width="220" alt="A Persian transcript with an English word in it, set right to left">
  <img src="docs/images/phone-languages-dark.png" width="220" alt="The list of languages with native names and sizes">
</p>

Transcripts are listed by day and can be searched and renamed. Tap a word to hear it; copy, share or save the text or the recording.

A recording stops after 30 minutes or when the page is hidden, and its audio is gone when you close the page unless you saved it. On iPhone and iPad, add Earshot to the Home Screen before downloading a language, or the browser may clear its storage.

## Mac

Earshot records your microphone as **Me** and the sound of the app you choose (Teams, Mattermost, a browser or any other) as **Others**, and writes the conversation as it happens. No bot joins the call.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/mac-call-dark.png">
    <img src="docs/images/mac-call-light.png" width="720" alt="The Mac app recording a call: turns labelled Me and Others, and a string that carries both voices.">
  </picture>
</p>

While it records, the menu bar item and the Dock icon move with the sound. Earshot tells you, on top of other apps, if somebody speaks another language, a side gives no sound or nobody has spoken for five minutes. <kbd>⌘</kbd><kbd>⇧</kbd><kbd>M</kbd> mutes your microphone for Earshot only; the people in the call still hear you.

**Dictation.** Turn it on under Settings. Hold <kbd>⌃</kbd><kbd>⌥</kbd><kbd>Space</kbd> and speak, or press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>D</kbd> to start and again to finish. Words appear at the cursor while you speak and are corrected there; in apps that do not allow this, they arrive when you finish. Cancel takes them back. If Earshot is not sure where the text belongs, it copies it instead. It never presses Return.

<p align="center"><img src="docs/images/mac-dictation.png" width="420" alt="The floating dictation panel with live words, the time, Cancel and Finish"></p>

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

Earshot records with the screen off, reads audio and video files that you open or share with it, and keeps your transcripts by day, to search, play and export.

<p align="center">
  <img src="docs/images/android-recording-light.png" width="220" alt="The Android app while recording, with words that are not final yet in grey">
  <img src="docs/images/android-keyboard-light.png" width="220" alt="The voice keyboard writing live words into the text field of another app">
  <img src="docs/images/android-persian-dark.png" width="220" alt="A finished Persian transcript in the dark theme, set right to left">
</p>

**Dictation** into other apps works in two ways, both off until you turn them on under Settings → Dictation:

- **Voice keyboard.** Switch to it like any other keyboard, then tap or hold the key and speak.
- **Floating button.** It appears beside your own keyboard when a text field is active. It uses Android's accessibility service. Tap or hold the microphone, drag it anywhere, or tap the dots for the language and settings.

Words appear in the field while you speak. If you type in between, Earshot leaves your text alone and continues at the cursor. If it cannot write safely, it copies the text. Password fields are skipped.

### Install

Download the APK from [releases](https://github.com/MohammadMRD/earshot/releases) on your phone, open it, and allow your browser to install apps when Android asks. If Android refuses the floating button, open **App info**, tap **⋮** and choose **Allow restricted settings**.

To build it yourself you need Java 17, Node.js, Rust and an accepted Android SDK licence. `android/setup.sh` fetches the other tools and builds the app.

## What to expect

The apps are young and the Android one has been tested mostly on an Android 15 emulator, so please [report](https://github.com/MohammadMRD/earshot/issues) what goes wrong. The models are very small: quick, but they make mistakes and sometimes skip a phrase, so check important text against the audio. One recording has one main language. Many models, Persian among them, also understand English said in between.

> [!IMPORTANT]
> Ask everyone in a call before you record it. In many places the law requires it.

## Build and contribute

```
web/      React, Tailwind, shadcn/ui, WebAssembly in workers
mac/      SwiftUI, Core Audio, the same engine compiled natively
android/  Kotlin, Jetpack Compose, the same engine through JNI
docs/     how it works, privacy, languages
```

```sh
cd web
npm ci
npm run build
npm start        # http://127.0.0.1:8080
```

See [CONTRIBUTING.md](CONTRIBUTING.md), [how it works](docs/architecture.md) and [privacy](docs/privacy.md). The pictures show the real interface with made-up text.

## Credits and license

Earshot is free software under the [GPL-3.0](LICENSE). The speech engine and models are [tinyasr](https://github.com/dkaraush/tinyasr) by dkaraush, published with [Telegram](https://huggingface.co/TelegramMessenger/TinyASR), under the GPL-3.0 with an [additional permission](web/public/vendor/LICENSE-EXCEPTION.md). Other parts and their licenses are listed in [web/README.md](web/README.md#third-party-parts-of-the-interface) and [mac/README.md](mac/README.md#licences).

Earshot is an independent project, not affiliated with Telegram, Microsoft or Mattermost.

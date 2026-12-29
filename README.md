<p align="center"><img src="docs/images/hero.png" alt="Earshot: speech to text that stays with you. A Mac window with a call transcript and a phone recording live."></p>

<p align="center">
  <a href="https://mohammadmrd.github.io/earshot/"><b>Open the web app</b></a> ·
  <a href="https://github.com/MohammadMRD/earshot/releases"><b>Download for Mac</b></a> ·
  <a href="docs/languages.md">Languages</a> ·
  <a href="docs/architecture.md">How it works</a>
</p>

<p align="center">
  <a href="https://github.com/MohammadMRD/earshot/actions/workflows/web.yml"><img src="https://github.com/MohammadMRD/earshot/actions/workflows/web.yml/badge.svg" alt="Web build"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-0d5a53" alt="License: GPL-3.0"></a>
</p>

Earshot turns speech into text on your own device. Download a language once, 30 to 40 MB, and it works without a connection. There is no account and no server, and your audio is never uploaded.

**Built on [TinyASR](https://huggingface.co/TelegramMessenger/TinyASR), Telegram's open speech recognition models** for 75 languages, small enough to run on a phone.

| | Web | Mac |
| --- | --- | --- |
| Live dictation | ✓ | ✓ |
| Audio and video files | ✓ | ✓ |
| Calls in Teams, Mattermost, a browser or any other app | | ✓ |
| Dictate into the text field of any app | | ✓ |
| Works offline | ✓ | ✓ |
| Runs on | Browsers with WebAssembly SIMD, tested in Chrome | Apple silicon, macOS 15 or later |

## Earshot for the web

**[mohammadmrd.github.io/earshot](https://mohammadmrd.github.io/earshot/)**

Open it, download a language, and install it from the browser menu if you like. From then on it starts and works offline.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/web-recording-dark.png">
    <img src="docs/images/web-recording-light.png" width="720" alt="The web app while recording: live text above, a sound string running through the record key below.">
  </picture>
</p>
<p align="center">
  <img src="docs/images/phone-recording-dark.png" width="220" alt="Live recording on a phone">
  <img src="docs/images/phone-persian-light.png" width="220" alt="A Persian transcript with an English word in it, set right to left">
  <img src="docs/images/phone-languages-dark.png" width="220" alt="The list of languages with native names and sizes">
</p>

- Live text that settles as you speak, with punctuation and paragraphs
- Tap a word to hear it; copy, share, save the text or the recording
- Right-to-left scripts, light and dark, keyboard use, reduced motion

On iPhone and iPad, add it to the Home Screen before downloading a language, because the browser may otherwise clear its storage. A recording stops after 30 minutes or when the page is hidden.

## Earshot for Mac

A native SwiftUI app. It records your microphone as **Me** and the sound of the app you choose as **Others**, and writes the conversation as it happens. No bot joins the call.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/mac-call-dark.png">
    <img src="docs/images/mac-call-light.png" width="720" alt="The Mac app recording a call: turns labelled Me and Others, and a string that carries both voices.">
  </picture>
</p>

**Dictate anywhere.** Hold <kbd>⌃</kbd><kbd>⌥</kbd><kbd>Space</kbd> and speak, or press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>D</kbd> to start and again to finish. The text appears at your cursor. Earshot never presses Return for you.

<p align="center"><img src="docs/images/mac-dictation.png" width="420" alt="The floating dictation panel with live words, the time, Cancel and Finish"></p>

### Install

1. Download the disk image from the [latest release](https://github.com/MohammadMRD/earshot/releases), open it and drag Earshot to Applications.
2. Open Earshot. macOS will say that it cannot check the app, because it is not notarized by Apple.
3. Go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. You only do this once per version.

The Mac app is young, so please [report](https://github.com/MohammadMRD/earshot/issues) what goes wrong. If you would rather build it yourself:

```sh
git clone https://github.com/MohammadMRD/earshot.git
cd earshot/mac
./build.sh
open build/Earshot.app
```

For that you need the Xcode Command Line Tools, Node.js and Rust. [mac/README.md](mac/README.md) has the details, the permissions macOS asks for, and the limits.

> [!IMPORTANT]
> Ask everyone in a call before you record it. In many places the law requires it.

## What to expect

Telegram's TinyASR models are very small. They are quick and good for their size, but they make mistakes and now and then skip a phrase, so check important text against the audio. One recording has one main language. Many models, Persian among them, also understand English said in between.

## Build and contribute

```
web/    the web app: React, Tailwind, shadcn/ui, WebAssembly in workers
mac/    the Mac app: SwiftUI, Core Audio, the same engine compiled natively
docs/   how it works, privacy, languages
```

```sh
cd web
npm ci
npm run build
npm start        # http://127.0.0.1:8080
```

See [CONTRIBUTING.md](CONTRIBUTING.md), [how it works](docs/architecture.md) and [privacy](docs/privacy.md). The pictures here show the real interface with sample text.

## Credits and license

Earshot is free software under the [GPL-3.0](LICENSE). The speech engine and models are [tinyasr](https://github.com/dkaraush/tinyasr) by dkaraush, published with [Telegram](https://huggingface.co/TelegramMessenger/TinyASR), under the GPL-3.0 with an [additional permission](web/public/vendor/LICENSE-EXCEPTION.md). Other parts and their licenses are listed in [web/README.md](web/README.md#third-party-parts-of-the-interface) and [mac/README.md](mac/README.md#licences).

Earshot is an independent project, not affiliated with Telegram, Microsoft or Mattermost.

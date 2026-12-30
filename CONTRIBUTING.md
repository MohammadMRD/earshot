# Contributing

Bug reports, fixes and translations of the interface are welcome. For a larger change, please open an issue first.

- **Web:** work in `web/`. `npm run dev` for hot reload, `npm run build` for the real thing. `npm test` needs macOS with Google Chrome; it tests the build in `dist/`.
- **Mac:** work in `mac/`. `./build.sh`, then `./build.sh test`. `build/Earshot.app/Contents/MacOS/Earshot --fake --check` runs the interface checks. After each build macOS asks for the permissions again.
- **Android:** work in `android/`. Run `./setup.sh` once, then `./gradlew assembleDebug testDebugUnitTest`. The tests in `androidTest` need an emulator.
- Keep the promise in [docs/privacy.md](docs/privacy.md): no uploads, no analytics, no new network use.
- Use only dependencies whose license fits the GPL-3.0. The web build stops at an unknown license.
- Never attach private recordings or transcripts to an issue.

Contributions are accepted under the GPL-3.0.

#!/bin/bash
set -euo pipefail
# usage: build.sh [app | dmg | core | test]
cd "$(dirname "$0")"
mkdir -p build
[[ -n "${EARSHOT_LOCKED:-}" ]] || EARSHOT_LOCKED=1 exec lockf -k build/.lock "./$(basename "$0")" "$@"
# In newer SDKs @State is a macro whose plugin comes only with Xcode; 26.5 builds with the Command Line Tools alone.
sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk
[[ -d $sdk ]] || sdk="$(xcrun --sdk macosx --show-sdk-path)"
export SDKROOT="${EARSHOT_SDK:-$sdk}"
export MACOSX_DEPLOYMENT_TARGET=15.0
export CARGO_TARGET_DIR="$PWD/.build-rust"
if [[ -d .toolchain/cargo ]]; then  # a Rust that belongs to this folder only
  export CARGO_HOME="$PWD/.toolchain/cargo" RUSTUP_HOME="$PWD/.toolchain/rustup" PATH="$PWD/.toolchain/cargo/bin:$PATH"
fi
cargo build --offline --locked --release --features c-api --manifest-path vendor/tinyasr/Cargo.toml
app=build/Earshot.app/Contents
res="$app/Resources"
mkdir -p "$res" "$app/MacOS"
node --input-type=module -e 'import {MODELS, BASE} from "../web/public/packs.js"; console.log(JSON.stringify({models:MODELS,base:BASE}))' > "$res/packs.json"
for f in silero_vad.onnx tinylid.bin tinypar.tpar; do
  src="../web/public/vendor/$f.gz"
  if [[ ! -f "$res/$f" || "$src" -nt "$res/$f" ]]; then gzip -dc "$src" > "$res/$f.tmp"; mv "$res/$f.tmp" "$res/$f"; fi
done
mkdir -p "$res/Licenses"
cp ../web/public/vendor/LICENSE* "$res/Licenses"
if [[ -d Resources ]]; then ditto Resources "$res"; fi
cp Info.plist "$app/Info.plist"
flags=(-target arm64-apple-macos15.0 -sdk "$SDKROOT" -O -I Sources/CTinyASR -I build)
link=(-L build -lEarshotCore -L "$CARGO_TARGET_DIR/release" -ltinyasr -framework Accelerate)
swiftc "${flags[@]}" -enable-testing -emit-library -static -emit-module -module-name EarshotCore Sources/Core/*.swift -emit-module-path build/EarshotCore.swiftmodule -o build/libEarshotCore.a
case "${1:-app}" in
  core) ;;
  test) swiftc "${flags[@]}" -parse-as-library Tests/CoreTests.swift "${link[@]}" -o build/CoreTests
    bash Tests/run.sh ;;
  app | dmg) swiftc "${flags[@]}" -parse-as-library Sources/App/*.swift "${link[@]}" -o "$app/MacOS/Earshot"
    if [[ "${1:-app}" = dmg ]]; then strip -Sx "$app/MacOS/Earshot"; fi
    codesign --force --sign - --entitlements Earshot.entitlements build/Earshot.app
    if [[ "${1:-app}" = dmg ]]; then
      version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)"
      rm -rf build/dmg; mkdir build/dmg; ditto build/Earshot.app build/dmg/Earshot.app; ln -s /Applications build/dmg/Applications
      hdiutil create -quiet -ov -volname Earshot -srcfolder build/dmg -format UDZO "build/Earshot-$version.dmg"; rm -rf build/dmg
      (cd build && shasum -a 256 "Earshot-$version.dmg" | tee "Earshot-$version.dmg.sha256")
    fi ;;
  *) exit 2 ;;
esac

#!/bin/bash
# Downloads everything the Android build needs (Android SDK and NDK parts, Kotlin, Compose), then builds the app.
# Safe to run again: finished downloads are kept. Usage: android/setup.sh [--check]
set -euo pipefail
cd "$(dirname "$0")"
repo="$(cd .. && pwd)"

# Neither curl nor Gradle reads the macOS proxy setting that VPN apps use, so pass it on.
proxy="${HTTPS_PROXY:-${https_proxy:-}}"
if [ -z "$proxy" ] && command -v scutil >/dev/null; then
  proxy="$(scutil --proxy | awk '$1=="HTTPSEnable"{on=$3} $1=="HTTPSProxy"{h=$3} $1=="HTTPSPort"{p=$3} END{if(on==1) print "http://" h ":" p}')"
fi
gradle=(./gradlew --console=plain)
if [ -n "$proxy" ]; then
  export HTTPS_PROXY="$proxy" HTTP_PROXY="$proxy"
  address="${proxy#*://}"; address="${address%/}"
  case $address in *@*) echo "A proxy with a password is not supported here."; exit 1 ;; esac
  for scheme in http https; do gradle+=("-D$scheme.proxyHost=${address%:*}" "-D$scheme.proxyPort=${address##*:}"); done
  echo "Using proxy $address"
fi

google=https://dl.google.com/android/repository
echo "1/3 Checking Google's download servers"
blocked=0
for url in "$google/repository2-3.xml" \
           https://dl.google.com/dl/android/maven2/androidx/compose/compose-bom/maven-metadata.xml; do
  code="$(curl -sL -m 30 -o /dev/null -w '%{http_code}' "$url" || true)"
  echo "  $code $url"
  [ "$code" = 200 ] || blocked=1
done
if [ $blocked = 1 ]; then
  echo "BLOCKED: Google refuses this connection. Switch the VPN to another country and run this again."
  exit 1
fi
echo "  OK, this connection works."
if [ "${1:-}" = --check ]; then exit 0; fi

echo "2/3 Checking tools"
java -version 2>&1 | head -1 || true
java -version >/dev/null 2>&1 || { echo "Install Java 17 first."; exit 1; }
command -v node >/dev/null || { echo "Install Node.js first."; exit 1; }
if ! command -v rustup >/dev/null; then
  export RUSTUP_HOME="$repo/mac/.toolchain/rustup" CARGO_HOME="$repo/mac/.toolchain/cargo"
  export PATH="$CARGO_HOME/bin:$PATH"
fi
command -v rustup >/dev/null || { echo "Install Rust first: https://rustup.rs"; exit 1; }
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
[ -f "$ANDROID_HOME/licenses/android-sdk-license" ] || { echo "Accept the Android SDK licence first (Android Studio, or sdkmanager --licenses)."; exit 1; }

# Gradle fetches the other SDK parts itself, but not the NDK, because the native code has its own build script.
ndk="$ANDROID_HOME/ndk/29.0.14206865" # the ndkVersion in app/build.gradle.kts
if [ ! -f "$ndk/source.properties" ]; then
  [ "$(uname)" = Darwin ] || { echo "Install NDK 29.0.14206865 first."; exit 1; }
  echo "  Downloading the Android NDK (large; an interrupted download continues next time)"
  zip=android-ndk-r29-darwin.zip
  part="$ANDROID_HOME/ndk/.setup"
  mkdir -p "$part"
  sha="$(curl -fsSL -m 60 "$google/repository2-3.xml" | tr -d '\n' | grep -oE "<checksum[^>]*>[0-9a-f]{40}</checksum>[[:space:]]*<url>$zip<" | grep -oE '[0-9a-f]{40}' | head -1 || true)"
  [ -n "$sha" ] || { echo "Could not read the NDK's checksum from Google. Run this again."; exit 1; }
  if ! echo "$sha  $part/$zip" | shasum -c - >/dev/null 2>&1; then
    curl -fL --retry 5 --retry-delay 3 -C - -o "$part/$zip" "$google/$zip" || { echo "The download stopped. Run this again to continue."; exit 1; }
    echo "$sha  $part/$zip" | shasum -c - || { rm -f "$part/$zip"; echo "The NDK download was damaged and is removed. Run this again."; exit 1; }
  fi
  rm -rf "$part/unpacked"
  unzip -q "$part/$zip" -d "$part/unpacked"
  mv "$part"/unpacked/android-ndk-* "$ndk"
  rm -rf "$part"
fi
grep -q '29.0.14206865' "$ndk/source.properties" || { echo "Unexpected NDK version in $ndk"; exit 1; }
echo "  NDK ready"

echo "3/3 Downloading and building. A few GB the first time; keep the VPN on."
# --continue: one failing task must not keep the others from downloading their parts.
if "${gradle[@]}" --continue assembleDebug assembleRelease assembleDebugAndroidTest testDebugUnitTest 2>&1 | tee setup.log; then
  echo "DONE. App: android/app/build/outputs/apk/debug/"
else
  echo "FAILED. Details are in android/setup.log"
  exit 1
fi

#!/bin/bash
# Real process tap, run as a signed app: macOS asks for the permission in the name of the app that was opened, and
# remembers it for exactly this binary. So it is rebuilt only when the capture code changed. usage: tap.sh <core dir> <work dir> <clip>
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; core="$1"; work="$2"; clip="$3"
app="${EARSHOT_TAP_APP:-$here/../build/EarshotCaptureTests.app}"; bin="$app/Contents/MacOS/EarshotCaptureTests"
sum="$(cat "$core/Devices.swift" "$here/TapTest.swift" | shasum -a 256)"
if [[ ! -x "$bin" || "$(cat "$app.sum" 2>/dev/null)" != "$sum" ]]; then
  rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
  swiftc -O -target arm64-apple-macos15.0 -sdk "$SDKROOT" -parse-as-library "$core/Devices.swift" "$here/TapTest.swift" -o "$bin"
  cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>io.github.mohammadmrd.earshot.capture-tests</string><key>CFBundleName</key><string>EarshotCaptureTests</string><key>CFBundleExecutable</key><string>EarshotCaptureTests</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/><key>NSAudioCaptureUsageDescription</key><string>Test only: records a clip that this test plays itself. No other app is recorded.</string></dict></plist>
P
  codesign --force --sign - "$app"; echo "$sum" > "$app.sum"
fi
trap 'pkill -f "$bin" 2>/dev/null || true' EXIT
open -gj -n "$app" --args "$clip" "$work/tap.txt" "$work/tap.caf"
for ((i=0;i<220;i++)); do [[ -f "$work/tap.txt" ]] && break; sleep 0.5; done
[[ -f "$work/tap.txt" ]] || echo "FAIL the tap test gave no answer" > "$work/tap.txt"
cat "$work/tap.txt"; echo
grep -q '^PASS' "$work/tap.txt"

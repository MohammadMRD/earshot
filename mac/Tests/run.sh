#!/bin/bash
# usage: run.sh [test...]   All of them without arguments. Four at a time; the benchmark runs alone.
set -uo pipefail
cd "$(dirname "$0")/.."
export bin="${EARSHOT_TESTS:-build/CoreTests}"
# Test packs and an English voice, fetched or made once.
cache=../web/.cache; mkdir -p $cache build
models=https://huggingface.co/TelegramMessenger/TinyASR/resolve/fd84d0d9d53869464859e521b7e783ddae89f056/models
for p in en-ru-uk fa; do [[ -f $cache/$p.tzf.gz ]] || { curl -fsSL "$models/$p.tzf.gz" -o $cache/$p.part && mv $cache/$p.part $cache/$p.tzf.gz; } || exit 1; done
if [[ ! -f $cache/voice.wav ]]; then
  say -v Samantha -r 145 -o $cache/voice.aiff "Hello world. This is a test of speech recognition. The weather is beautiful today."
  afconvert -f WAVE -d LEI16@16000 -c 1 $cache/voice.aiff $cache/voice.wav
fi
export work="$(mktemp -d "$PWD/build/test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
"$bin" packs "$work/base" || exit 1
one() {
  mkdir -p "$work/$1"; ln -s "$work/base/Packs" "$work/$1/Packs"
  local t=$SECONDS out code
  out="$("$bin" "$1" "$work/$1" 2>&1)"; code=$?
  printf '%s\n   (%s, %d s)\n' "$out" "$1" $((SECONDS - t)); return $code
}
export -f one
tests=("$@"); [[ $# -gt 0 ]] || tests=(turns gaps full downloads drift files call callMute paused boundedStop refused hanging unfinished unequal leaks crashed renewals long late muted failing idle missing ring owners calls patience removed race write chosen languages)
status=0
printf '%s\n' "${tests[@]}" | xargs -P 4 -I{} bash -c 'one {}' || status=1
if [[ $# -eq 0 ]]; then
  # On their own, because they measure time.
  for t in noticed callsHeard dictation bench; do one $t || status=1; done
  clip="${EARSHOT_CLIP:-$PWD/Tests/fixtures/persian-english.wav}"
  if Tests/tap.sh Sources/Core "$work" "$clip"; then "$bin" tapped "$work/base" "$work/tap.caf" || status=1; else status=1; fi
fi
[[ $status = 0 ]] && echo "ALL PASSED" || echo "SOME FAILED"
exit $status

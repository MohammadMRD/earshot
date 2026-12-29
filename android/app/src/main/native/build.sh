#!/bin/bash
# usage: NDK=... API=... CARGO_TARGET_DIR=... build.sh <output> <abi>...
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
engine="$here/../../../../../mac/vendor/tinyasr"
out="$1"; shift
bin="$(echo "$NDK"/toolchains/llvm/prebuilt/*/bin)"
targets=()
for abi in "$@"; do
  case $abi in
    arm64-v8a) targets+=(aarch64-linux-android) ;;
    armeabi-v7a) targets+=(armv7-linux-androideabi) ;;
    x86_64) targets+=(x86_64-linux-android) ;;
    *) echo "Unknown ABI $abi" >&2; exit 2 ;;
  esac
done
if command -v rustup >/dev/null; then rustup target add "${targets[@]}"; fi
# The engine's 32-bit kernels need NEON, which that Rust target leaves out.
export CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_RUSTFLAGS="-Ctarget-feature=+neon"
cargo build --offline --locked --release --lib --features c-api --manifest-path "$engine/Cargo.toml" "${targets[@]/#/--target=}"
rm -rf "${out:?}"/*
for abi in "$@"; do
  target="${targets[0]}"; targets=("${targets[@]:1}")
  mkdir -p "$out/$abi"
  "$bin/${target/#armv7-/armv7a-}$API-clang" -shared -fPIC -O2 -Wall -Wextra -Werror -fvisibility=hidden -I"$engine/include" \
    "$here/jni.c" "$CARGO_TARGET_DIR/$target/release/libtinyasr.a" -o "$out/$abi/libearshot.so" \
    -Wl,-soname,libearshot.so -Wl,--gc-sections -Wl,--exclude-libs,ALL -Wl,-z,max-page-size=16384 -Wl,--no-undefined -Wl,-s -llog -ldl -lm
done

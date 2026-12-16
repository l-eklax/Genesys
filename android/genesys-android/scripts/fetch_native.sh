#!/usr/bin/env bash
# Скачивает и собирает нативные части: hev-socks5-tunnel (туннель) и ByeDPI (движок обхода).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NDK="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
[ -d "$NDK" ] || { echo "NDK не найден (ANDROID_NDK_HOME)"; exit 1; }
TC="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
JNI="$ROOT/app/src/main/jni"

if [ ! -d "$JNI/hev-socks5-tunnel" ]; then
  git clone --recursive --depth 1 --shallow-submodules https://github.com/heiher/hev-socks5-tunnel "$JNI/hev-socks5-tunnel"
fi

W="$ROOT/build/byedpi"
rm -rf "$W"; mkdir -p "$ROOT/build"
git clone --depth 1 https://github.com/hufrea/byedpi "$W"
SRC=$(ls "$W"/*.c | grep -v 'win_' || true)

for pair in "arm64-v8a:aarch64-linux-android" "armeabi-v7a:armv7a-linux-androideabi"; do
  abi="${pair%%:*}"; tr="${pair##*:}"
  out="$ROOT/app/src/main/jniLibs/$abi"; mkdir -p "$out"
  ok=0
  for api in 24 29 30; do
    if "$TC/${tr}${api}-clang" -O2 -std=gnu99 -D_GNU_SOURCE -I"$W" -fPIE -pie -o "$out/libbyedpi.so" $SRC 2>"$ROOT/build/err-$abi.txt"; then ok=1; break; fi
  done
  if [ "$ok" != 1 ]; then echo "ByeDPI не собрался для $abi:"; cat "$ROOT/build/err-$abi.txt"; exit 1; fi
  "$TC/llvm-strip" "$out/libbyedpi.so" || true
  echo "ByeDPI $abi OK"
done

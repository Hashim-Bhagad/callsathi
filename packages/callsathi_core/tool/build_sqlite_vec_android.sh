#!/usr/bin/env bash
# Builds the Android arm64 sqlite-vec loadable extension from the pinned
# v0.1.9 amalgamation, with 16 KB ELF page alignment, and installs it as
# app/android/app/src/main/jniLibs/arm64-v8a/libsqlite_vec.so.
#
# Why not the release's prebuilt android-aarch64 build: it is linked with
# NDK 27 and 4 KB LOAD alignment. On a phone with a 16 KB page kernel, one
# such library puts the whole app in page-size compat mode, with a warning
# at first launch (developer.android.com/guide/practices/page-sizes).
#
# The flags match upstream's `make loadable` for Android (release.yaml,
# build-android-extensions: aarch64-linux-android21-clang, -fPIC -shared
# -O3 -lm, no SIMD flags), plus -Wl,-z,max-page-size=16384.
#
# Usage: tool/build_sqlite_vec_android.sh   (run from packages/callsathi_core)
# Needs: the Android NDK r28 or newer (ANDROID_NDK_HOME, or the default SDK path).
set -euo pipefail

VERSION="0.1.9"
VEC_URL="https://github.com/asg017/sqlite-vec/releases/download/v${VERSION}/sqlite-vec-${VERSION}-amalgamation.tar.gz"
# The release's published asset digest.
VEC_SHA="3acd67cb4aff080c7050926fd3cf8227905fe5b7ee3829d8ee5024ab1283cf61"
# Headers only (sqlite3.h, sqlite3ext.h): the version upstream vendors for v0.1.9.
SQLITE_URL="https://www.sqlite.org/2024/sqlite-amalgamation-3450300.zip"
SQLITE_SHA="ea170e73e447703e8359308ca2e4366a3ae0c4304a8665896f068c736781c651"

NDK="${ANDROID_NDK_HOME:-$HOME/Android/Sdk/ndk/28.2.13676358}"
BIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
CC="$BIN/aarch64-linux-android21-clang"
[[ -x "$CC" ]] || { echo "No NDK clang at $CC (set ANDROID_NDK_HOME)" >&2; exit 1; }

cd "$(dirname "$0")/.."
OUT="../../app/android/app/src/main/jniLibs/arm64-v8a/libsqlite_vec.so"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fsSL --retry 3 -o "$tmp/vec.tar.gz" "$VEC_URL"
echo "$VEC_SHA  $tmp/vec.tar.gz" | sha256sum -c -
curl -fsSL --retry 3 -o "$tmp/sqlite.zip" "$SQLITE_URL"
echo "$SQLITE_SHA  $tmp/sqlite.zip" | sha256sum -c -

mkdir -p "$tmp/src" "$tmp/vendor"
tar -xzf "$tmp/vec.tar.gz" -C "$tmp/src" sqlite-vec.c sqlite-vec.h
unzip -q -j "$tmp/sqlite.zip" \
  'sqlite-amalgamation-3450300/sqlite3.h' 'sqlite-amalgamation-3450300/sqlite3ext.h' -d "$tmp/vendor"

"$CC" -fPIC -shared -Wall -Wextra -I"$tmp/vendor" -O3 -ffile-prefix-map="$tmp"=. -Wl,-z,max-page-size=16384 \
  "$tmp/src/sqlite-vec.c" -o "$tmp/libsqlite_vec.so" -lm

# Every LOAD segment must be 16 KB aligned.
if "$BIN/llvm-readelf" -lW "$tmp/libsqlite_vec.so" | awk '$1=="LOAD" && $NF!="0x4000" && $NF!="0x10000" {bad=1} END {exit !bad}'; then
  echo "libsqlite_vec.so is not 16 KB aligned" >&2
  exit 1
fi
"$BIN/llvm-nm" -D --defined-only "$tmp/libsqlite_vec.so" | grep -q ' sqlite3_vec_init$'

install -m 0644 "$tmp/libsqlite_vec.so" "$OUT"
echo "${VERSION} built from the amalgamation (${VEC_SHA}) with $(basename "$NDK"), 16 KB pages; $(sha256sum "$OUT" | cut -d' ' -f1)" \
  > "$(dirname "$OUT")/../SQLITE_VEC_VERSION.txt"
echo "-> $OUT"

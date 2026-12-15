#!/usr/bin/env bash
# Downloads the pinned sqlite-vec loadable builds into native/ and verifies
# their SHA-256 (ADR-0008 amendment). The binaries are untrusted data: they
# stay in native/ and are only ever loaded through
# sqlite3.ensureExtensionLoaded(SqliteExtension.inLibrary(..., 'sqlite3_vec_init')).
#
#   native/linux-x64/vec0.so      laptop tests and tool/vec_spike.dart
#   native/android-arm64/vec0.so  reference only: the app ships the 16 KB aligned build from
#                                 tool/build_sqlite_vec_android.sh, not this prebuilt (4 KB pages)
#
# Usage: tool/fetch_sqlite_vec.sh   (run from packages/callsathi_core)
set -euo pipefail

VERSION="0.1.9"
BASE="https://github.com/asg017/sqlite-vec/releases/download/v${VERSION}"

# Tarball SHA-256s, checked against the release's published asset digests on
# 2026-12-14.
declare -A SHA=(
  [linux-x86_64]="b959baa1d8dc88861b1edb337b8587178cdcb12d60b4998f9d10b6a82052d5d7"
  [android-aarch64]="76f60d4d2d89d2e5070ef8f1868c52b140a10200dbe98b0c2ca7a4d02d483eaa"
)
declare -A DEST=(
  [linux-x86_64]="native/linux-x64"
  [android-aarch64]="native/android-arm64"
)

cd "$(dirname "$0")/.."
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

for target in linux-x86_64 android-aarch64; do
  name="sqlite-vec-${VERSION}-loadable-${target}.tar.gz"
  echo "Fetching ${name}"
  curl -fsSL --retry 3 -o "${tmp}/${name}" "${BASE}/${name}"
  got="$(sha256sum "${tmp}/${name}" | cut -d' ' -f1)"
  if [[ "${got}" != "${SHA[$target]}" ]]; then
    echo "SHA-256 mismatch for ${name}: expected ${SHA[$target]}, got ${got}" >&2
    exit 1
  fi
  mkdir -p "${tmp}/${target}"
  # Extract only the one expected member; refuse anything else.
  tar -xzf "${tmp}/${name}" -C "${tmp}/${target}" vec0.so
  mkdir -p "${DEST[$target]}"
  install -m 0644 "${tmp}/${target}/vec0.so" "${DEST[$target]}/vec0.so"
  echo "${VERSION} ${got}" > "${DEST[$target]}/VERSION"
  echo "  -> ${DEST[$target]}/vec0.so ($(sha256sum "${DEST[$target]}/vec0.so" | cut -d' ' -f1))"
done

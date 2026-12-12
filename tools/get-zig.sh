#!/bin/bash
# Install the pinned Zig toolchain into .toolchain/ (not committed) and verify its SHA-256.
# Usage: tools/get-zig.sh     Prints the path of the zig executable on success.
#
# The hashes below were copied from https://ziglang.org/download/index.json (fetched over HTTPS
# on 2026-12-04). The archive is verified against them before anything is extracted. The minisign
# signature is not checked: that would need a second tool on every machine, and the pinned hash
# already fixes the exact bytes that get installed.
#
# The downloaded archive is kept in .toolchain/archive/ so CI can cache it; it is hash-checked
# again every time it is extracted, so a tampered cache cannot be installed.
set -euo pipefail

ZIG_VERSION="0.17.1"

case "$(uname -s)-$(uname -m)" in
  MINGW*-x86_64|MSYS*-x86_64) target="x86_64-windows"; ext="zip"
    sha="b03f477a1943673e02aca0f570e8030dffd536ce1f45cbc4d3326ec31159562e" ;;
  MINGW*-aarch64|MSYS*-aarch64) target="aarch64-windows"; ext="zip"
    sha="4789895bdb1e312a2ea73b2a7c0a0cc8d2ab62ba6976e834a7c54cf443377c15" ;;
  Linux-x86_64) target="x86_64-linux"; ext="tar.xz"
    sha="3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a" ;;
  Linux-aarch64) target="aarch64-linux"; ext="tar.xz"
    sha="a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795" ;;
  *) echo "unsupported host: $(uname -s)-$(uname -m)" >&2; exit 1 ;;
esac

root="$(cd "$(dirname "$0")/.." && pwd)"
dest="$root/.toolchain"
name="zig-$target-$ZIG_VERSION"
exe="$dest/$name/zig"
[ "$ext" = "zip" ] && exe="$exe.exe"
stamp="$dest/$name/.verified-$sha"

# The stamp is written only after a complete, verified extraction has been moved into place.
if [ -f "$stamp" ] && [ -x "$exe" ]; then echo "$exe"; exit 0; fi

mkdir -p "$dest/archive"

# One installer at a time: a second run waits for the first instead of deleting its work.
lock="$dest/.lock"
waited=0
until mkdir "$lock" 2>/dev/null; do
  waited=$((waited + 1))
  if [ "$waited" -gt 300 ]; then echo "timed out waiting for $lock (remove it if no install is running)" >&2; exit 1; fi
  sleep 1
done
tmp="$dest/.tmp-$$"
trap 'rm -rf "$tmp"; rmdir "$lock" 2>/dev/null || true' EXIT
if [ -f "$stamp" ] && [ -x "$exe" ]; then echo "$exe"; exit 0; fi

archive="$dest/archive/$name.$ext"
if ! [ -f "$archive" ] || ! echo "$sha  $archive" | sha256sum -c - >/dev/null 2>&1; then
  rm -f "$archive"
  curl -fsSL --retry 3 -o "$archive.part" "https://ziglang.org/download/$ZIG_VERSION/$name.$ext"
  mv "$archive.part" "$archive"
fi
echo "$sha  $archive" | sha256sum -c - >&2

rm -rf "$tmp" "$dest/$name"
mkdir -p "$tmp"
if [ "$ext" = "zip" ]; then
  if command -v unzip >/dev/null 2>&1; then
    unzip -q -o "$archive" -d "$tmp"
  else
    # Git for Windows does not always include unzip. Pass native paths as data
    # so PowerShell also handles spaces and quotes in the checkout location.
    ZIG_ARCHIVE="$(cygpath -w "$archive")" ZIG_EXTRACT_DIR="$(cygpath -w "$tmp")" \
      powershell.exe -NoProfile -NonInteractive -Command \
        'Expand-Archive -LiteralPath $env:ZIG_ARCHIVE -DestinationPath $env:ZIG_EXTRACT_DIR -Force'
  fi
else
  tar -xJf "$archive" -C "$tmp"
fi
# On Windows a scanner can briefly hold files in a freshly extracted tree, so retry the rename.
moved=0
for attempt in 1 2 3 4 5; do
  if mv "$tmp/$name" "$dest/$name" 2>/dev/null; then moved=1; break; fi
  sleep 2
done
[ "$moved" = 1 ] || { echo "could not move the toolchain into place" >&2; exit 1; }
: > "$stamp"
echo "$exe"

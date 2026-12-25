#!/bin/bash
# Build the Rattle research toolchain in one private folder, and link it here as ./toolchain.
# Usage: setup.sh WORKSPACE       Takes hours, about 32 GiB of memory, and network access.
#
# Everything (rustup, Cargo, Bazel, their caches, a private HOME) stays inside WORKSPACE. Nothing global
# changes. Rattle is an unmaintained research preview with known soundness holes and no security audit:
# read its THREAT_MODEL.md, and give it only input that you trust.
set -euo pipefail
[ $# = 1 ] || { sed -n '2,8p' "$0"; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$1"; W="$(realpath "$1")"

RATTLE_COMMIT=3237c1496bb7566637d2bacf51c67d8c984d4e56
RUSTUP_SHA=dd881cd289f588cae10e098b675fe77e2dc66cba7246a2ef2381f33a0f363c13
BAZELISK_SHA=37c6c243a5a0d2cb6a16a74012c108c47ae9eb5c0455251881e66e7f393a4ce1

mkdir -p "$W"/{dl,home,bin,gnu,rustup,cargo,logs}
fetch() { # URL SHA256 FILE
  [ -f "$W/dl/$3" ] || curl -fsSL -o "$W/dl/$3" "$1"
  echo "$2  $W/dl/$3" | sha256sum -c - >&2
}
fetch https://static.rust-lang.org/rustup/archive/1.29.4/x86_64-unknown-linux-gnu/rustup-init "$RUSTUP_SHA" rustup-init
fetch https://github.com/bazelbuild/bazelisk/releases/download/v1.31.0/bazelisk-linux-amd64 "$BAZELISK_SHA" bazelisk
install -m 755 "$W/dl/bazelisk" "$W/bin/bazelisk"; chmod +x "$W/dl/rustup-init"
if [ ! -d "$W/rattle/.git" ]; then
  git init -q "$W/rattle"
  git -C "$W/rattle" fetch -q --depth 1 https://github.com/anthropics/rattle "$RATTLE_COMMIT"
  git -C "$W/rattle" checkout -q FETCH_HEAD
fi

# Rattle's scripts want GNU coreutils. Ubuntu installs those as gnu* beside the uutils ones.
if ! ls --version | grep -q GNU; then
  for file in /usr/bin/gnu*; do
    case "$(dpkg -S "$file" 2>/dev/null)" in gnu-coreutils*) ln -sfn "$file" "$W/gnu/${file#/usr/bin/gnu}" ;; esac
  done
fi

cat > "$W/env.sh" <<END
export W=$W
export HOME=$W/home RUSTUP_HOME=$W/rustup CARGO_HOME=$W/cargo BAZELISK_HOME=$W/bazelisk
export XDG_CACHE_HOME=$W/home/.cache
export PATH=$W/gnu:$W/bin:$W/cargo/bin:/usr/bin:/bin
unset RUSTC RUSTFLAGS CARGO_TARGET_DIR
END
cat > "$W/bin/bazel" <<'END'
#!/bin/bash
# Keep Bazel's output and server inside the workspace.
exec "$W/bin/bazelisk" --output_user_root="$W/bazel-root" --max_idle_secs=600 --host_jvm_args=-Xmx6g "$@"
END
chmod +x "$W/bin/bazel"
source "$W/env.sh"
[ -x "$W/cargo/bin/rustup" ] || "$W/dl/rustup-init" -y --no-modify-path --profile minimal --default-toolchain none
(cd "$W/rattle/antt" && rustup target add x86_64-unknown-linux-musl)
ln -sfn "$W/rattle" "$here/toolchain"
if [ ! -x "$W/rattle/rattle/build/rattle" ]; then
  (cd "$W/rattle/rattle" && nice -n 10 ./bootstrap.sh)
fi
sha256sum "$W/rattle/rattle/build/rattle"

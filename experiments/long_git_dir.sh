#!/bin/bash
# A relative GIT_DIR that makes the path longer than 1,024 bytes must show no branch. A port that carries on
# with an empty path would read /HEAD, so this runs static programs with a folder of its own as `/`.
# Usage: long_git_dir.sh STATIC_PROGRAM...     Needs `unshare -r`, which some systems switch off.
set -euo pipefail
work="$(mktemp -d /tmp/ggcc-root-XXXXXX)"; trap 'rm -rf "$work"' EXIT
mkdir "$work/tmp"; echo "ref: refs/heads/wrong" > "$work/HEAD"; status=0
show() { printf '{"cwd":"/tmp"}' | GIT_DIR="$1" COLUMNS=200 NO_COLOR=1 unshare -r chroot "$work" /program; }
for program in "$@"; do
  cp "$program" "$work/program"; chmod 755 "$work/program"; bad=""
  # The control: this branch must be found, or the rest shows nothing.
  case "$(show /)" in *wrong) ;; *) bad=" control" ;; esac
  for size in 1000 1018 1019 1020 1021 1024 1100; do
    case "$(show "$(printf "%${size}s" | tr ' ' g)")" in *wrong*) bad="$bad $size" ;; *ctx*) ;; *) bad="$bad $size(no line)" ;; esac
  done
  rm "$work/program"; echo "${bad:+FAIL}${bad:-ok  } $program"; [ -z "$bad" ] || status=1
done
exit "$status"

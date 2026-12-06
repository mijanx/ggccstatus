#!/usr/bin/env bash
# Self-test of tools/release-fetch.sh against a fake `gh` that serves releases from a temporary
# directory: the staged release must pass, and every way a release can differ from what the build
# job staged must be refused, for the right reason. Runs offline, on Linux and in Git Bash.
#
#   bash tools/test-release-fetch.sh
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/ggcc-release-fetch.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"

# The fake answers exactly the calls release-fetch.sh makes. Release N lives in $FAKE_ROOT/N
# (tag.txt, draft.txt, files/); $FAKE_ROOT/tag-commit.txt is what the tag names. Like the real API,
# it lists assets in neither name nor id order (reverse name order here) and gives them irregular
# ids, so the script's own sort by name is what makes the file list match.
cat > "$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
shopt -s dotglob nullglob
[ "$1" = api ] || { echo "fake gh: unexpected call: $*" >&2; exit 2; }
shift
accept="" jq="" path=""
while [ $# -gt 0 ]; do
  case "$1" in
    -H) accept="$2"; shift 2 ;;
    --jq) jq="$2"; shift 2 ;;
    *) path="$1"; shift ;;
  esac
done
ids=(830073631 830073633 830073630 830073635 830073629 830073640 830073641)
assets() {  # "id path" per asset of release $1, in the fake's API order
  local files=("$FAKE_ROOT/$1"/files/*) i
  for ((i = ${#files[@]} - 1; i >= 0; i--)); do echo "${ids[i]}$1 ${files[i]}"; done
}
case "$path" in
  repos/o/r/commits/refs/tags/v9.9.9) cat "$FAKE_ROOT/tag-commit.txt" ;;
  repos/o/r/releases/assets/*)
    [ "$accept" = "Accept: application/octet-stream" ] || { echo "fake gh: no octet-stream" >&2; exit 2; }
    want="${path##*/}"
    for rel in "$FAKE_ROOT"/[0-9]*; do
      while read -r aid file; do [ "$aid" = "$want" ] && { cat "$file"; exit 0; }; done < <(assets "${rel##*/}")
    done
    echo "fake gh: HTTP 404 (asset $want)" >&2; exit 1 ;;
  repos/o/r/releases/*)
    rel="${path##*/}"
    [ -d "$FAKE_ROOT/$rel" ] || { echo "fake gh: HTTP 404 (release $rel)" >&2; exit 1; }
    case "$jq" in
      *tag_name*) echo "$(cat "$FAKE_ROOT/$rel/tag.txt") $(cat "$FAKE_ROOT/$rel/draft.txt")" ;;
      *assets*) while read -r aid file; do echo "$aid ${file##*/}"; done < <(assets "$rel") ;;
      *) echo "fake gh: unexpected jq: $jq" >&2; exit 2 ;;
    esac ;;
  *) echo "fake gh: HTTP 404 for $path" >&2; exit 1 ;;
esac
EOF
chmod +x "$tmp/bin/gh"
# The fake must be the gh that release-fetch.sh runs (on Windows, ahead of gh.exe in Git Bash).
found_gh="$(PATH="$tmp/bin:$PATH" command -v gh)"
[ "$found_gh" = "$tmp/bin/gh" ] || { echo "the fake gh is not found first on PATH: $found_gh"; exit 1; }

commit=1111111111111111111111111111111111111111
release() {  # release ID TAG DRAFT: a release exactly as the build job stages it
  local d="$tmp/rel/$1"
  rm -rf "$d"; mkdir -p "$d/files"
  echo "$2" > "$d/tag.txt"; echo "$3" > "$d/draft.txt"
  for f in ggccstatus-aarch64-linux ggccstatus-aarch64-windows.exe ggccstatus-x86_64-linux ggccstatus-x86_64-windows.exe; do
    echo "binary $f of release $1" > "$d/files/$f"
  done
  (cd "$d/files" && sha256sum ggccstatus-* > SHA256SUMS)
}
stage() {  # release 42 is the staged draft; release 43 is another release of the same tag
  rm -rf "$tmp/rel"; mkdir -p "$tmp/rel"
  echo "$commit" > "$tmp/rel/tag-commit.txt"
  release 42 v9.9.9 true
  release 43 v9.9.9 false
  good_sums="$(sha256sum "$tmp/rel/42/files/SHA256SUMS" | cut -d' ' -f1)"
}

failures=0
run() {  # run EXPECT LABEL [ID] [STATE] [SUMS] [PATTERN]: PATTERN must appear in the output of a refusal
  local expect="$1" label="$2" id="${3:-42}" state="${4:-draft}" sums="${5-$good_sums}" pattern="${6:-}" rc=0
  (cd "$tmp" && PATH="$tmp/bin:$PATH" FAKE_ROOT="$tmp/rel" GITHUB_REF_NAME=v9.9.9 GITHUB_REPOSITORY=o/r \
    SUMS="$sums" COMMIT="$commit" bash "$root/tools/release-fetch.sh" "$id" "$tmp/out" "$state") > "$tmp/log" 2>&1 || rc=$?
  local ok=no
  if [ "$expect" = pass ] && [ "$rc" = 0 ]; then
    ok=yes
  elif [ "$expect" = fail ] && [ "$rc" != 0 ] && grep -q -- "$pattern" "$tmp/log"; then
    ok=yes
  fi
  if [ "$ok" = yes ]; then
    echo "ok   $label"
  else
    echo "FAIL $label (expected $expect${pattern:+ with \"$pattern\"}, exit $rc)"; sed 's/^/     /' "$tmp/log"
    failures=$((failures + 1))
  fi
}

stage; run pass "the staged draft"
files="$(cd "$tmp/out" && LC_ALL=C; shopt -s dotglob; echo *)"
if [ "$files" = "SHA256SUMS ggccstatus-aarch64-linux ggccstatus-aarch64-windows.exe ggccstatus-x86_64-linux ggccstatus-x86_64-windows.exe" ] &&
   cmp -s "$tmp/out/ggccstatus-x86_64-linux" "$tmp/rel/42/files/ggccstatus-x86_64-linux"; then
  echo "ok   the staged draft's files are the ones downloaded"
else
  echo "FAIL the downloaded files are not the staged ones: $files"; failures=$((failures + 1))
fi
stage; echo stale > "$tmp/out/stale"; run pass "a stale file in the output directory is cleared"
[ ! -e "$tmp/out/stale" ] || { echo "FAIL a stale file survived"; failures=$((failures + 1)); }
stage; echo false > "$tmp/rel/42/draft.txt"; run pass "the published release, checked after publishing" 42 published
stage; run fail "a draft where a published release is expected" 42 published "$good_sums" "expected tag v9.9.9 with draft=false"
stage; echo false > "$tmp/rel/42/draft.txt"; run fail "a published release where the draft is expected" 42 draft "$good_sums" "expected tag v9.9.9 with draft=true"
stage; run fail "the other release of the same tag" 43 published "$good_sums" "SHA256SUMS changed since the build job"
stage; echo true > "$tmp/rel/43/draft.txt"; run fail "another draft of the same tag" 43 draft "$good_sums" "SHA256SUMS changed since the build job"
stage; echo v9.9.8 > "$tmp/rel/42/tag.txt"; run fail "a release of another tag" 42 draft "$good_sums" "expected tag v9.9.9"
stage; echo 2222222222222222222222222222222222222222 > "$tmp/rel/tag-commit.txt"; run fail "the tag moved to another commit" 42 draft "$good_sums" "now names 2222"
stage; run fail "a release that does not exist" 44 draft "$good_sums" "HTTP 404"
stage; run fail "an id that is not a number" "42;x" draft "$good_sums" "not a release id"
stage; run fail "an unknown state" 42 maybe "$good_sums" "unknown state"
stage; echo x > "$tmp/rel/42/files/extra"; run fail "an extra file" 42 draft "$good_sums" "unexpected files"
stage; echo x > "$tmp/rel/42/files/.hidden"; run fail "an extra hidden file" 42 draft "$good_sums" "unexpected files"
stage; rm "$tmp/rel/42/files/ggccstatus-aarch64-linux"; run fail "a missing file" 42 draft "$good_sums" "unexpected files"
stage; rm "$tmp/rel/42/files/"*; run fail "no files at all" 42 draft "$good_sums" "unexpected files"
stage; echo tampered > "$tmp/rel/42/files/ggccstatus-x86_64-linux"; run fail "a tampered binary" 42 draft "$good_sums" "FAILED"
stage; echo tampered > "$tmp/rel/42/files/ggccstatus-x86_64-linux"
(cd "$tmp/rel/42/files" && sha256sum ggccstatus-* > SHA256SUMS)
run fail "a tampered binary with a matching new SHA256SUMS" 42 draft "$good_sums" "SHA256SUMS changed since the build job"
stage; run fail "SUMS from another build" 42 draft 0000 "SHA256SUMS changed since the build job"
stage; run fail "SUMS not set" 42 draft "" "set SUMS"

# The file list must not depend on the locale's collation, which puts SHA256SUMS last in en_US.
if locale -a 2>/dev/null | grep -q -i '^en_US\.utf-*8$'; then
  stage; LC_ALL=en_US.UTF-8 run pass "the staged draft, in a UTF-8 locale"
fi

if [ "$failures" != 0 ]; then echo "$failures release-fetch case(s) failed"; exit 1; fi
echo "release-fetch: the staged release passes and every altered one is refused for the right reason"

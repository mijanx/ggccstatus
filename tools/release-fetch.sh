#!/usr/bin/env bash
# Downloads the release with the numeric id ID into DIR and checks it before anything uses it:
#   - it is a release of the tag $GITHUB_REF_NAME, in the state STATE (draft or published), and
#     that tag still names the commit being released ($COMMIT, by default this checkout's HEAD);
#   - it holds exactly the five release files, nothing else;
#   - SHA256SUMS is the file the build job wrote (its sha256 is $SUMS);
#   - every file matches SHA256SUMS.
# The release is addressed by id, never by tag, so every job acts on the release the build job
# created even if another release with the same tag exists. Used by release.yml and tested by
# tools/test-release-fetch.sh; needs GH_TOKEN, gh and sha256sum.
#
#   release-fetch.sh ID DIR [draft|published]
set -euo pipefail
id="${1:?usage: release-fetch.sh ID DIR [draft|published]}"
dir="${2:?usage: release-fetch.sh ID DIR [draft|published]}"
state="${3:-draft}"
: "${GITHUB_REF_NAME:?}" "${GITHUB_REPOSITORY:?}" "${SUMS:?set SUMS to the sha256 of SHA256SUMS from the build job}"
commit="${COMMIT:-$(git rev-parse HEAD)}"
case "$id" in "" | *[!0-9]*) echo "not a release id: '$id'"; exit 1 ;; esac
case "$state" in draft) want_draft=true ;; published) want_draft=false ;; *) echo "unknown state: $state"; exit 1 ;; esac
expected="SHA256SUMS ggccstatus-aarch64-linux ggccstatus-aarch64-windows.exe ggccstatus-x86_64-linux ggccstatus-x86_64-windows.exe"
api="repos/$GITHUB_REPOSITORY/releases"

info="$(gh api "$api/$id" --jq '.tag_name + " " + (.draft | tostring)')"
if [ "$info" != "$GITHUB_REF_NAME $want_draft" ]; then
  echo "release $id is '$info'; expected tag $GITHUB_REF_NAME with draft=$want_draft"; exit 1
fi
tagged="$(gh api "repos/$GITHUB_REPOSITORY/commits/refs/tags/$GITHUB_REF_NAME" --jq .sha)"
if [ "$tagged" != "$commit" ]; then
  echo "the tag $GITHUB_REF_NAME now names $tagged, not the commit being released, $commit"; exit 1
fi

assets="$(gh api "$api/$id" --jq '.assets[] | (.id | tostring) + " " + .name' | LC_ALL=C sort -k2)"
names="$(printf '%s\n' "$assets" | cut -d' ' -f2- | tr '\n' ' ' | sed 's/ *$//')"
if [ "$names" != "$expected" ]; then echo "unexpected files in release $id: '$names'"; exit 1; fi

rm -rf "$dir"
mkdir -p "$dir"
# The names were checked against the fixed list above, so they are safe as file names.
while read -r asset name; do
  gh api -H "Accept: application/octet-stream" "$api/assets/$asset" > "$dir/$name"
done <<< "$assets"

actual="$(sha256sum "$dir/SHA256SUMS" | cut -d' ' -f1)"
if [ "$actual" != "$SUMS" ]; then echo "SHA256SUMS changed since the build job: $actual, expected $SUMS"; exit 1; fi
cd "$dir"
sha256sum -c SHA256SUMS

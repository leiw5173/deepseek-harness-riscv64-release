#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd)
if [[ $# != 2 ]]; then
  printf 'Usage: %s RELEASE_TAG_OR_EMPTY OUTPUT_DIR\n' "$0" >&2
  exit 2
fi
release=$1
output=$2
tag_pattern='^dsh-v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?-bianbu\.[1-9][0-9]*$'
stable_tag_pattern='^dsh-v([0-9]+)\.([0-9]+)\.([0-9]+)-bianbu\.([1-9][0-9]*)$'
if [[ -z "$release" ]]; then
  candidates=$(gh api --paginate "repos/$GH_REPO/releases?per_page=100" \
    --jq '.[] | select(.draft == false and .prerelease == false and .author.login == "github-actions[bot]") | .tag_name')
  release=$(python3 -c '
import re
import sys

pattern = re.compile(sys.argv[1])
choices = []
for tag in sys.stdin.read().splitlines():
    if match := pattern.fullmatch(tag):
        choices.append((tuple(map(int, match.groups())), tag))
print(max(choices, default=((), ""))[1])
' "$stable_tag_pattern" <<< "$candidates")
  if [[ -z "$release" ]]; then
    printf 'No verified stable release to prepare.\n'
    exit 0
  fi
fi
[[ "$release" =~ $tag_pattern ]]
release_info=$(gh api "repos/$GH_REPO/releases/tags/$release")
jq -e '.draft == false and .author.login == "github-actions[bot]"' <<< "$release_info" >/dev/null
if [[ "${BIANBU_UPLOAD:-false}" == true ]]; then
  if [[ ! "$release" =~ $stable_tag_pattern ]] || ! jq -e '.prerelease == false' <<< "$release_info" >/dev/null; then
    printf 'Scheduled Bianbu preparation requires a stable release: %s\n' "$release" >&2
    exit 1
  fi
  if jq -e '.assets[] | select(.name == "bianbu-community-submission.json" and .state == "uploaded")' \
       <<< "$release_info" >/dev/null; then
    printf '%s has already been submitted to Bianbu.\n' "$release"
    exit 0
  fi
fi

git -C "$project" fetch --no-tags origin "refs/tags/$release:refs/tags/$release"
commit=$(git -C "$project" rev-parse "refs/tags/$release^{commit}")
upstream=${release#dsh-v}
upstream=${upstream%-bianbu.*}
version="${upstream/-/\~}-${release##*.}"
deb="deepseek-harness_${version}_riscv64.deb"
asset=${deb//\~/.}
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
patterns=(--pattern "$asset" --pattern "$asset.sha256" --pattern "$asset.build.json" --pattern "$asset.verify.log")
gh release download "$release" "${patterns[@]}" --dir "$work"
(
  cd "$work"
  sha256sum --check --strict "$asset.sha256"
  if [[ "$asset" != "$deb" ]]; then
    for suffix in '' .build.json .verify.log; do
      mv -- "$asset$suffix" "$deb$suffix"
    done
  fi
  sha256sum -- "$deb" > "$deb.sha256"
)
bash "$project/scripts/build-community-upload.sh" "$work/$deb" "$commit" "$output"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  printf 'tag=%s\nchanges=%s\n' "$release" "$output/${deb%.deb}.changes" >> "$GITHUB_OUTPUT"
fi

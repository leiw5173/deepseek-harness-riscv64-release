#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd)
if [[ $# != 2 ]]; then
  printf 'Usage: %s RELEASE_TAG_OR_EMPTY OUTPUT_DIR\n' "$0" >&2
  exit 2
fi
release=$1
output=$2
tag_pattern='^dsh-v[0-9]+\.[0-9]+\.[0-9]+(-(beta|rc)\.[0-9]+)?-bianbu\.[1-9][0-9]*$'
debian_version() {
  local upstream=${1#dsh-v}
  upstream=${upstream%-bianbu.*}
  printf '%s-%s' "${upstream/-/\~}" "${1##*.}"
}

if [[ -z "$release" ]]; then
  baseline=$(gh api "repos/$GH_REPO/releases/tags/dsh-v0.2.2-rc.5-bianbu.5" --jq .published_at)
  [[ "$baseline" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T ]]
  candidates=$(gh api --paginate "repos/$GH_REPO/releases?per_page=100" \
    --jq '.[] | select(.draft == false and .author.login == "github-actions[bot]") |
      select(all(.assets[]; .name != "bianbu-community-submission.json" or .state != "uploaded")) |
      [.published_at, .tag_name] | @tsv')
  next_version=
  while IFS=$'\t' read -r published_at candidate; do
    [[ "$candidate" =~ $tag_pattern ]] || continue
    [[ "$published_at" < "$baseline" ]] && continue
    candidate_version=$(debian_version "$candidate")
    if [[ -z "$next_version" ]] || dpkg --compare-versions "$candidate_version" lt "$next_version"; then
      release=$candidate
      next_version=$candidate_version
    fi
  done <<< "$candidates"
  if [[ -z "$release" ]]; then
    printf 'No verified non-Alpha release awaiting Bianbu submission.\n'
    exit 0
  fi
fi
[[ "$release" =~ $tag_pattern ]]
release_info=$(gh api "repos/$GH_REPO/releases/tags/$release")
jq -e '.draft == false and .author.login == "github-actions[bot]"' <<< "$release_info" >/dev/null
if [[ "${BIANBU_UPLOAD:-false}" == true ]]; then
  if jq -e '.assets[] | select(.name == "bianbu-community-submission.json" and .state == "uploaded")' \
       <<< "$release_info" >/dev/null; then
    printf '%s has already been submitted to Bianbu.\n' "$release"
    exit 0
  fi
fi

git -C "$project" fetch --no-tags origin "refs/tags/$release:refs/tags/$release"
commit=$(git -C "$project" rev-parse "refs/tags/$release^{commit}")
version=$(debian_version "$release")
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

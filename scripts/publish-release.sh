#!/usr/bin/env bash
set -euo pipefail
shopt -s nullglob

if [[ $# != 4 ]]; then
  printf 'Usage: %s UPSTREAM_TAG UPSTREAM_COMMIT REVISION OUTPUT_DIR\n' "$0" >&2
  exit 2
fi
tag=$1
commit=$2
revision=$3
cd "$4"
debs=(deepseek-harness_*_riscv64.deb)
[[ ${#debs[@]} == 1 && "$commit" =~ ^[0-9a-f]{40}$ && "$revision" =~ ^[1-9][0-9]*$ ]]
[[ "$tag" =~ ^dsh-v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?$ ]]
deb=${debs[0]}
version=${tag#dsh-v}
deb_version="${version/-/\~}-$revision"
release="$tag-bianbu.$revision"
[[ "$deb" == "deepseek-harness_${deb_version}_riscv64.deb" ]]
grep -Fx "Verified installed package $deb_version on riscv64" "$deb.verify.log"
grep -Fx "Bundled Node fetch verified on riscv64" "$deb.verify.log"
grep -Fx "Verified runtime permissions for desktop users" "$deb.verify.log"
grep -Fx "Verified dsh --version as non-root" "$deb.verify.log"
sha256sum --check --strict "$deb.sha256"
python3 - "$deb.build.json" "$commit" "$deb_version" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    manifest = json.load(stream)
assert manifest["upstream_commit"] == sys.argv[2]
assert manifest["debian_version"] == sys.argv[3]
assert manifest["suite"] == "resolute" and manifest["architecture"] == "riscv64"
PY

existing=$(gh api --paginate "repos/$GH_REPO/releases?per_page=100" \
  --jq ".[] | select(.tag_name == \"$release\") | .draft")
if [[ "$existing" == false ]]; then
  printf 'Release %s already published.\n' "$release"
  exit 0
elif [[ "$existing" == true ]]; then
  printf 'An unpublished draft exists for %s. Check its assets before retrying.\n' "$release" >&2
  exit 1
fi

if [[ -n "${RELEASE_BRANCH:-}" ]]; then
  head=$(gh api "repos/$GH_REPO/branches/$RELEASE_BRANCH" --jq .commit.sha)
  if [[ "$head" != "${GITHUB_SHA:?Set the packaging repository commit}" ]]; then
    printf 'The release branch advanced during the build. Build the release from the current default branch.\n' >&2
    exit 1
  fi
fi

channel=(--latest=false)
if [[ "$version" == *-* ]]; then
  channel=(--prerelease --latest=false)
else
  releases=$(gh api --paginate "repos/$GH_REPO/releases?per_page=100" \
    --jq '.[] | select(.draft == false and .prerelease == false) | .tag_name')
  latest=true
  while IFS= read -r published; do
    if [[ "$published" =~ ^dsh-v([0-9]+\.[0-9]+\.[0-9]+)-bianbu\.([0-9]+)$ ]] &&
      dpkg --compare-versions "${BASH_REMATCH[1]}-${BASH_REMATCH[2]}" gt "$deb_version"; then
      latest=false
      break
    fi
  done <<< "$releases"
  channel=("--latest=$latest")
fi
printf -v notes 'Upstream [%s](https://github.com/deepseek-ai/deepseek-harness/releases/tag/%s) at `%s`. Debian package `%s`, verified on riscv64 Bianbu Resolute.' \
  "$tag" "$tag" "$commit" "$deb_version"

# GitHub normalizes tildes in asset names. Write the checksum using the download name.
asset=${deb//\~/.}
upload=$(mktemp -d "$PWD/.release.XXXXXX")
trap 'rm -rf -- "$upload"' EXIT
ln -- "$deb" "$upload/$asset"
ln -- "$deb.build.json" "$upload/$asset.build.json"
ln -- "$deb.verify.log" "$upload/$asset.verify.log"
(cd "$upload"; sha256sum -- "$asset" > "$asset.sha256")
gh release create "$release" "$upload/$asset" "$upload/$asset.sha256" "$upload/$asset.build.json" "$upload/$asset.verify.log" \
  --target "${GITHUB_SHA:?Set the packaging repository commit}" "${channel[@]}" \
  --title "DeepSeek Harness $version for Bianbu riscv64" \
  --notes "$notes"

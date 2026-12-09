#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
if [[ $# != 3 ]]; then
  printf 'Usage: %s UPSTREAM_TAG UPSTREAM_COMMIT OUTPUT_DIR\n' "$0" >&2
  exit 2
fi
tag=$1
commit=$2
mkdir -p -- "$3"
output=$(realpath -e -- "$3")
[[ "$tag" =~ ^dsh-v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?$ && "$commit" =~ ^[0-9a-f]{40}$ ]]
work=$(mktemp -d "${TMPDIR:-/tmp}/dsh-js-build.XXXXXX")
trap 'rm -rf -- "$work"' EXIT

git -C "$work" init -q
git -C "$work" remote add upstream https://github.com/deepseek-ai/deepseek-harness.git
git -C "$work" fetch --depth=1 --no-tags upstream "refs/tags/$tag:refs/tags/$tag"
git -C "$work" checkout --quiet --detach "$tag"
test "$(git -C "$work" rev-parse HEAD)" = "$commit"
if ! git -C "$work" apply --check "$root/riscv64.patch"; then
  printf 'RISC-V adaptation needs rebasing for %s\n' "$tag" >&2
  exit 1
fi
git -C "$work" apply --index "$root/riscv64.patch"
cd "$work"
export CI=true LEFTHOOK=0 DSH_CLIENT_COMMIT_HASH="$commit"

narb_version=$(python3 "$root/scripts/adapt-lockfile.py" pnpm-lock.yaml)
bash "$root/scripts/download-inputs.sh" "$output" "$narb_version"
mkdir tools-pnpm
tar -xzf "$output/pnpm.tgz" --strip-components=1 -C tools-pnpm
export npm_execpath="$work/tools-pnpm/bin/pnpm.mjs"
manager=$(node -p 'require("./package.json").packageManager.split("+")[0]')
test "$manager" = "pnpm@$(node "$npm_execpath" --version)"
if grep -q '^supportedArchitectures:' pnpm-workspace.yaml; then
  printf 'Review the upstream supportedArchitectures before changing it.\n' >&2
  exit 1
fi
cat >> pnpm-workspace.yaml <<'YAML'

supportedArchitectures:
  os: [linux]
  cpu: [x64, riscv64]
  libc: [glibc]
YAML
store_parent="$work"
if [[ -n "${DSH_REGISTRY_CACHE:-}" ]]; then
  digest=$(sha256sum < pnpm-lock.yaml)
  store_parent="$DSH_REGISTRY_CACHE/${digest%% *}"
  mkdir -p -- "$store_parent"
fi
# The dedicated fetch flags keep the numeric values pnpm passes to Undici.
node "$npm_execpath" install --frozen-lockfile --ignore-scripts --prefer-offline \
  --registry "${DSH_NPM_REGISTRY:-https://registry.npmjs.org}" --store-dir "$store_parent/registry-store" \
  --config.side-effects-cache=false --fetch-timeout=90000 --fetch-retries=2
node "$npm_execpath" run build:artifacts
node "$npm_execpath" run build:check

git restore --worktree pnpm-workspace.yaml
python3 "$root/scripts/artifact-archive.py" "$work" "$output/source-and-js.tar.gz"
tar -C "$store_parent" -cf "$output/registry-store.tar" registry-store
printf '%s\n' "$commit" > "$output/upstream.commit"
printf '%s\n' "$tag" > "$output/upstream.tag"
(cd "$output"; sha256sum -- node-riscv64.tar.xz pnpm.tgz node-addon-api.tgz require-builtin.tar.gz \
  registry-store.tar source-and-js.tar.gz upstream.commit upstream.tag > SHA256SUMS)

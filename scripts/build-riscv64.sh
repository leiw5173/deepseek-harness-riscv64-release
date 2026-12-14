#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd)
if [[ $# != 3 ]]; then
  printf 'Usage: %s INPUT_DIR DEBIAN_REVISION OUTPUT_DIR\n' "$0" >&2
  exit 2
fi
input=$(realpath -e -- "$1")
revision=$2
mkdir -p -- "$3"
output=$(realpath -e -- "$3")
[[ $(uname -m) == riscv64 && $(dpkg --print-architecture) == riscv64 ]]
[[ $(. /etc/os-release; printf '%s' "$VERSION_CODENAME") == resolute ]]
(cd "$input"; sha256sum --check --strict SHA256SUMS)

work=$(mktemp -d "$output/.native-build.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
node_home="$work/node"
pnpm_home="$work/pnpm"
source="$work/source"
mkdir -p "$node_home" "$pnpm_home" "$source/native-deps/"{require-builtin,node-addon-api}
tar -xJf "$input/node-riscv64.tar.xz" --strip-components=1 -C "$node_home"
tar -xzf "$input/pnpm.tgz" --strip-components=1 -C "$pnpm_home"
tar -xzf "$input/source-and-js.tar.gz" -C "$source"
tar -xf "$input/registry-store.tar" -C "$work"
tar -xzf "$input/require-builtin.tar.gz" -C "$source/native-deps/require-builtin"
tar -xzf "$input/node-addon-api.tgz" --strip-components=1 -C "$source/native-deps/node-addon-api"

read -r commit < "$input/upstream.commit"
read -r tag < "$input/upstream.tag"
export PATH="$node_home/bin:$PATH"
export XDG_CACHE_HOME="$work/cache" XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/data" XDG_STATE_HOME="$work/state"
export npm_execpath="$pnpm_home/bin/pnpm.mjs"
export DSH_PNPM_STORE="$work/registry-store" DSH_PNPM_CACHE="$work/cache/pnpm"
export CI=true LEFTHOOK=0 npm_config_offline=true DSH_CLIENT_COMMIT_HASH="$commit"
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy all_proxy
cd "$source"
test "dsh-v$(node -p 'require("./apps/cli/package.json").version')" = "$tag"
node "$npm_execpath" install --frozen-lockfile --offline --trust-lockfile --ignore-scripts \
  --store-dir "$DSH_PNPM_STORE" --config.side-effects-cache=false
rm -rf -- debian/build
node --import tsx/esm scripts/debian/stage-runtime.ts
python3 scripts/debian/build-native.py
(
  cd debian/build/runtime
  node --input-type=commonjs <<'JS'
const assert = require('node:assert/strict')
const { createRequire } = require('node:module')
const entry = 'node-addon-require-builtin'
const version = require(entry + '/package.json').version
const fromEntry = createRequire(require.resolve(entry))
assert.equal(fromEntry('node-addon-native-custom-loader/package.json').version, version)
const api = require(entry)
const info = api.getBindingInfo()
assert.equal(info.backend, 'nodeabi')
assert.equal(info.abi, 'node-v' + process.versions.modules)
assert.equal(info.bindingPath, info.localBindingPath)
assert.equal(typeof api.requireBuiltin('internal/modules/cjs/loader').Module, 'function')
console.log('Verified require-builtin', version, info.abi, process.arch)
JS
)
bash "$project/build-deb.sh" debian/build/runtime "$node_home" "$pnpm_home" "$commit" "$revision" "$output"

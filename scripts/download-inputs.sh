#!/usr/bin/env bash
set -euo pipefail

case "$2" in
  0.1.9) narb_commit=a58d3599a2e551d7d706d1ff796c9fd4bbaff63c ;;
  0.1.10)
    # Compatibility test only. Keep the lockfile's 0.1.10 entry and loader,
    # and build the riscv64 Node-ABI binding from the public 0.1.9 source.
    printf 'Testing the 0.1.10 npm entry with the native 0.1.9 source on riscv64\n' >&2
    narb_commit=a58d3599a2e551d7d706d1ff796c9fd4bbaff63c
    ;;
  *) printf 'No vetted RISC-V source pin for node-addon-require-builtin %s\n' "$2" >&2; exit 78 ;;
esac
if [[ "$1" == --check ]]; then exit 0; fi
output=$(realpath -e -- "$1")
fetch() {
  local name=$1 url=$2 digest=$3
  curl --fail --silent --show-error --location --retry 3 --connect-timeout 15 \
    --max-time 300 "$url" --output "$output/$name"
  printf '%s  %s\n' "$digest" "$output/$name" | sha256sum --check --status
}
fetch node-riscv64.tar.xz \
  https://unofficial-builds.nodejs.org/download/release/v24.23.0/node-v24.23.0-linux-riscv64.tar.xz \
  7edde598b94b2196b1ac596cdad03b6bfc6741bb8e191e6c963565beccea6dc5
fetch pnpm.tgz https://registry.npmjs.org/pnpm/-/pnpm-11.28.5.tgz \
  1ef4e447a68713656064f3f174c0f44719960a043a3fe2299169d08cf1dbf8ee
fetch node-addon-api.tgz https://registry.npmjs.org/node-addon-api/-/node-addon-api-8.9.0.tgz \
  19b87e2ce3a77fec0121ac97d7db088aae28aacfff481adab50d5f61b70e68f4

narb=$(mktemp -d "$output/.narb.XXXXXX")
trap 'rm -rf -- "$narb"' EXIT
git -C "$narb" init -q
git -C "$narb" fetch --depth=1 --no-tags https://github.com/deepseek-ai/dsh-node-addon-require-builtin.git "$narb_commit"
test "$(git -C "$narb" rev-parse FETCH_HEAD)" = "$narb_commit"
git -C "$narb" archive --format=tar.gz -o "$output/require-builtin.tar.gz" "$narb_commit"

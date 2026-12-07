#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd)
if [[ $# != 6 ]]; then
  printf 'Usage: %s SSH_HOST INPUT_DIR DEBIAN_REVISION OUTPUT_DIR UPSTREAM_TAG UPSTREAM_COMMIT\n' "$0" >&2
  exit 2
fi
host=$1
inputs=$2
revision=$3
mkdir -p -- "$4"
output=$(realpath -e -- "$4")
tag=$5
commit=$6
[[ "$host" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ && "$revision" =~ ^[1-9][0-9]*$ ]]
[[ "$tag" =~ ^dsh-v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?$ && "$commit" =~ ^[0-9a-f]{40}$ ]]
remote_root=${K3_BUILDER_WORK_ROOT:-dsh-builds}
[[ "$remote_root" =~ ^([a-zA-Z0-9_.-]+/)*[a-zA-Z0-9_.-]+$ && ! "$remote_root" =~ (^|/)\.\.?(/|$) ]]
staged=${K3_STAGED_INPUTS:-}
[[ -z "$staged" || "$staged" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]*$ ]]
ssh_flags=(-o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=15)
remote=$(ssh "${ssh_flags[@]}" "$host" "set -eu; umask 077; mkdir -p '$remote_root'; cd '$remote_root'; mktemp -d run.XXXXXXXX")
[[ "$remote" =~ ^run\.[a-zA-Z0-9]{8}$ ]]
remote="$remote_root/$remote"
trap 'ssh "${ssh_flags[@]}" "$host" "rm -rf -- $remote" </dev/null || :' EXIT

# Bundle only version-controlled packaging inputs. Transfer the registry store
# as a file archive, so the offline board needs no external registry access.
git -C "$project" archive --format=tar.gz HEAD |
  ssh "${ssh_flags[@]}" "$host" "set -eu; cd '$remote'; mkdir project input output; tar -xzf - -C project"
remote_input="$remote/input"
if [[ -n "$staged" ]]; then
  remote_input="$remote_root/staged/$staged"
else
  tar -C "$inputs" -cf - SHA256SUMS source-and-js.tar.gz registry-store.tar node-riscv64.tar.xz \
    pnpm.tgz node-addon-api.tgz require-builtin.tar.gz upstream.commit upstream.tag |
    ssh "${ssh_flags[@]}" "$host" "tar -xf - -C '$remote_input'"
fi

ssh "${ssh_flags[@]}" "$host" "set -euo pipefail
  cd '$remote'
  if test -f ../build-env.sh; then . ../build-env.sh; fi
  input=\$HOME/'$remote_input'
  test \"\$(cat \"\$input/upstream.tag\")\" = '$tag'
  test \"\$(cat \"\$input/upstream.commit\")\" = '$commit'
  bash project/scripts/build-riscv64.sh \"\$input\" '$revision' output
  for deb in output/*.deb; do
    bash project/verify-deb.sh \"\$deb\" 2>&1 | tee \"\$deb.verify.log\"
  done"
scp "${ssh_flags[@]}" "$host:$remote/output/deepseek-harness_*" "$output/"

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
staged=${K3_STAGED_INPUTS:--}
[[ "$staged" == - || "$staged" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]*$ ]]
work=$(mktemp -d "$output/.transfer.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
git -C "$project" archive --format=tar.gz -o "$work/project.tar.gz" HEAD

files=(-C "$work" project.tar.gz)
if [[ "$staged" == - ]]; then
  files+=(-C "$(realpath -e "$inputs")" SHA256SUMS source-and-js.tar.gz registry-store.tar
    node-riscv64.tar.xz pnpm.tgz node-addon-api.tgz require-builtin.tar.gz upstream.commit upstream.tag)
fi
tar -cf - "${files[@]}" |
  ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ConnectTimeout=15 \
    "$host" dsh-build "$tag" "$commit" "$revision" "$staged" > "$work/results.tar"

version=${tag#dsh-v}
package="deepseek-harness_${version/-/\~}-${revision}_riscv64.deb"
python3 -c '
import sys
import tarfile

archive, output, package = sys.argv[1:]
expected = {package + suffix for suffix in ("", ".sha256", ".build.json", ".verify.log")}
with tarfile.open(archive) as result:
    members = result.getmembers()
    if len(members) != len(expected) or {member.name for member in members if member.isfile()} != expected:
        raise SystemExit("Unexpected K3 results")
    result.extractall(output, filter="data")
' "$work/results.tar" "$output" "$package"
(cd "$output"; sha256sum --check --strict "$package.sha256")

#!/usr/bin/env bash
set -euo pipefail
umask 077

control=$(cd -- "$(dirname -- "$0")" && pwd)
root=$(dirname "$control")
read -r method tag commit revision staged extra <<< "${SSH_ORIGINAL_COMMAND:-}"
if [[ "$method" == dsh-probe && -z "$tag" ]]; then
  uname -m
  exit
fi
[[ "$method" == dsh-build && -z "$extra" ]]
[[ "$tag" =~ ^dsh-v[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?$ && "$commit" =~ ^[0-9a-f]{40}$ ]]
[[ "$revision" =~ ^[1-9][0-9]*$ && ( "$staged" == - || "$staged" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]*$ ) ]]

work=$(mktemp -d "$root/run.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/project" "$work/input" "$work/out"
python3 -c '
import shutil
import sys
import tarfile
from pathlib import Path

work = Path(sys.argv[1])
files = {"project.tar.gz": work}
if sys.argv[2] == "-":
    inputs = "SHA256SUMS source-and-js.tar.gz registry-store.tar node-riscv64.tar.xz pnpm.tgz node-addon-api.tgz require-builtin.tar.gz upstream.commit upstream.tag"
    files.update((name, work / "input") for name in inputs.split())
with tarfile.open(fileobj=sys.stdin.buffer, mode="r|") as stream:
    for item in stream:
        if item.name not in files or not item.isfile():
            raise SystemExit(f"Unexpected input {item.name!r}")
        with (files.pop(item.name) / item.name).open("xb") as out:
            shutil.copyfileobj(stream.extractfile(item), out)
if files:
    raise SystemExit(f"Missing inputs: {sorted(files)}")
' "$work" "$staged"
python3 -c 'import sys,tarfile; tarfile.open(sys.argv[1]).extractall(sys.argv[2], filter="data")' \
  "$work/project.tar.gz" "$work/project"

input="$work/input"
if [[ "$staged" != - ]]; then input="$root/staged/$staged"; fi
test "$(cat "$input/upstream.tag")" = "$tag"
test "$(cat "$input/upstream.commit")" = "$commit"
tooling="$(dirname "$(dirname "$root")")/.tooling"
mounts=()
if [[ -d "$tooling" ]]; then mounts+=(--ro-bind "$tooling" "$tooling"); fi
if [[ -f "$root/build-env.sh" ]]; then mounts+=(--ro-bind "$root/build-env.sh" "$root/build-env.sh"); fi

# Keep source build scripts away from personal files and limit writes to this job.
bwrap --unshare-user --unshare-pid --unshare-net --unshare-ipc --die-with-parent \
  --ro-bind / / --dev /dev --proc /proc --tmpfs /tmp --tmpfs /run \
  --tmpfs /home --tmpfs /root --tmpfs /srv --tmpfs /mnt --tmpfs /media --tmpfs /var \
  --bind "$work" "$work" --ro-bind "$input" "$input" "${mounts[@]}" --chdir "$work" -- \
  bash -euo pipefail -c '
    if [[ -f "$1" ]]; then . "$1"; fi
    bash project/scripts/build-riscv64.sh "$2" "$3" out
  ' build "$root/build-env.sh" "$input" "$revision" >&2

# Use the verifier installed by the board administrator outside the job directory.
shopt -s nullglob
debs=("$work"/out/deepseek-harness_*_riscv64.deb)
[[ ${#debs[@]} == 1 && -d "$work/out" && ! -L "$work/out" ]]
deb=${debs[0]}
version=${tag#dsh-v}
package_version="${version/-/\~}-$revision"
[[ "$deb" == "$work/out/deepseek-harness_${package_version}_riscv64.deb" ]]
for file in "$deb" "$deb.sha256" "$deb.build.json"; do [[ -f "$file" && ! -L "$file" ]]; done
[[ $(dpkg-deb -f "$deb" Version) == "$package_version" ]]
test ! -e "$deb.verify.log"
bash "$control/verify-deb.sh" "$deb" 2>&1 | tee "$deb.verify.log" >&2
name=$(basename "$deb")
tar -C "$work/out" -cf - "$name" "$name.sha256" "$name.build.json" "$name.verify.log"

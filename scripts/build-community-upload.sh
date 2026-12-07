#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd)
if [[ $# != 3 ]]; then
  printf 'Usage: %s VERIFIED_DEB PACKAGING_COMMIT OUTPUT_DIR\n' "$0" >&2
  exit 2
fi
deb=$(realpath -e -- "$1")
packaging_commit=$2
mkdir -p -- "$3"
output=$(realpath -e -- "$3")
[[ "$packaging_commit" =~ ^[0-9a-f]{40}$ ]]
git -C "$project" cat-file -e "$packaging_commit^{commit}"

package=deepseek-harness
version=$(dpkg-deb -f "$deb" Version)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(~(alpha|beta|rc)\.[0-9]+)?-[1-9][0-9]*$ ]]
arch=riscv64
name="${package}_${version}_$arch"
[[ $(basename "$deb") == "$name.deb" ]]
[[ $(dpkg-deb -f "$deb" Package) == "$package" && $(dpkg-deb -f "$deb" Architecture) == "$arch" ]]
grep -Fx "Verified installed package $version on $arch" "$deb.verify.log"
(cd "$(dirname -- "$deb")"; sha256sum --check --strict "$name.deb.sha256")

maintainer=$(git -C "$project" show "$packaging_commit:debian/maintainer")
[[ "$maintainer" =~ ^[^\<\>]+\ \<[^[:space:]\<\>]+@[^[:space:]\<\>]+\>$ ]]
[[ $(dpkg-deb -f "$deb" Maintainer) == "$maintainer" ]]
upstream=${version%-*}
tag="dsh-v${upstream/\~/-}"
commit=$(python3 - "$deb.build.json" "$version" "$tag" <<'PY'
import json
import re
import sys

with open(sys.argv[1], encoding="utf-8") as stream:
    manifest = json.load(stream)
version, tag = sys.argv[2:]
commit = manifest["upstream_commit"]
assert re.fullmatch(r"[0-9a-f]{40}", commit)
assert manifest["debian_version"] == version and "dsh-v" + manifest["upstream_version"] == tag
assert manifest["architecture"] == "riscv64" and manifest["suite"] == "resolute"
print(commit)
PY
)

work=$(mktemp -d "$output/.community.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
orig="${package}_${upstream}.orig.tar.gz"
if [[ -n "${DSH_UPSTREAM_ARCHIVE:-}" ]]; then
  cp -- "$DSH_UPSTREAM_ARCHIVE" "$work/$orig"
else
  curl --fail --silent --show-error --location --retry 3 --connect-timeout 15 --max-time 300 \
    "https://codeload.github.com/deepseek-ai/deepseek-harness/tar.gz/$commit" -o "$work/$orig"
fi
python3 - "$work/$orig" "$work" "$package-$commit" "$tag" <<'PY'
import json
from pathlib import Path
import sys
import tarfile

archive, work, root, tag = sys.argv[1:]
with tarfile.open(archive) as source:
    entries = source.getmembers()
    if not entries or any(Path(item.name).parts[0] != root for item in entries):
        raise SystemExit("Unexpected upstream archive paths")
    source.extractall(work, members=entries, filter="data")
with (Path(work) / root / "apps/cli/package.json").open(encoding="utf-8") as stream:
    if "dsh-v" + json.load(stream)["version"] != tag:
        raise SystemExit("Upstream archive has the wrong CLI version")
PY
source="$work/$package-$upstream"
mv -- "$work/$package-$commit" "$source"
[[ ! -e "$source/debian" ]]
mkdir -p -- "$source/debian/source" "$source/debian/bridge"
git -C "$project" archive "$packaging_commit" build-deb.sh riscv64.patch debian licenses \
  scripts/adapt-lockfile.py scripts/artifact-archive.py scripts/build-js.sh scripts/build-riscv64.sh \
  scripts/check-elf.py scripts/download-inputs.sh | tar -xf - -C "$source/debian/bridge"
cp -- "$source/debian/bridge/debian/copyright" "$source/debian/copyright"
install -m 0755 "$project/packaging/community/rules" "$source/debian/rules"
install -m 0644 "$project/packaging/community/README.source" "$source/debian/README.source"
printf '3.0 (quilt)\n' > "$source/debian/source/format"
printf '%s\n%s\n' "$tag" "$commit" > "$source/debian/upstream"
{
  printf 'Source: %s\nSection: devel\nPriority: optional\nMaintainer: %s\n' "$package" "$maintainer"
  printf 'Build-Depends: dpkg-dev, build-essential, python3, patch, rsync, musl-tools, cmake, ninja-build\n'
  printf 'Standards-Version: 4.7.2\nRules-Requires-Root: no\n'
  printf 'Homepage: https://github.com/deepseek-ai/deepseek-harness\n\n'
  dpkg-deb -f "$deb" Package Architecture Depends Recommends Description
} > "$source/debian/control"
printf '%s (%s) experimental; urgency=medium\n\n  * Package upstream %s for Bianbu riscv64.\n\n -- %s  %s\n' \
  "$package" "$version" "$tag" "$maintainer" "$(LC_ALL=C date -Ru)" > "$source/debian/changelog"

cp -- "$deb" "$work/"
(
  cd "$source"
  dpkg-source -b .
  dpkg-distaddfile "$name.deb" devel optional
  DEB_HOST_ARCH="$arch" dpkg-genchanges -sa -u"$work" -O"$work/$name.changes"
)
grep -Fx 'Distribution: experimental' "$work/$name.changes"
grep -Fx "Architecture: source $arch" "$work/$name.changes"
grep -Fx "Version: $version" "$work/$name.changes"
dpkg-source --require-strong-checksums -x "$work/${package}_${version}.dsc" "$work/unpacked"
test -f "$work/unpacked/debian/bridge/riscv64.patch"
for file in "$orig" "${package}_${version}.debian.tar.xz" "${package}_${version}.dsc" "$name.deb" "$name.changes"; do
  cp -- "$work/$file" "$output/$file"
done
printf 'Prepared %s\n' "$output/$name.changes"

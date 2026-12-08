#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd)
if [[ $# != 2 ]]; then
  printf 'Usage: %s CHANGES check|upload\n' "$0" >&2
  exit 2
fi
changes=$(realpath -e -- "$1")
mode=$2
[[ "$mode" == check || "$mode" == upload ]]
: "${BIANBU_UPLOAD_FINGERPRINT:?Set the registered Bianbu OpenPGP fingerprint}"
[[ "$BIANBU_UPLOAD_FINGERPRINT" =~ ^[0-9A-F]{40}$ ]]

cd "$(dirname -- "$changes")"
changes=$(basename "$changes")
[[ "$changes" =~ ^deepseek-harness_[0-9]+\.[0-9]+\.[0-9]+(~(alpha|beta|rc)\.[0-9]+)?-[1-9][0-9]*_riscv64\.changes$ ]]
grep -Fx 'Distribution: experimental' "$changes"
grep -Fx 'Architecture: source riscv64' "$changes"
if [[ "$mode" == upload ]]; then
  base=${changes%_riscv64.changes}
  upstream=${base%-*}
  vips="${upstream}.orig-vipssources.tar.gz"
  has_vips=$(dpkg-deb --fsys-tarfile "${changes%.changes}.deb" |
    tar -tf - | awk '/\/node_modules\/@img\/sharp-libvips-linux-riscv64\/lib\/libvips-cpp\.so\./ {found = 1} END {print found + 0}')
  if [[ "$has_vips" == 1 ]] &&
     { [[ ! -f "$vips" ]] || ! grep -F " $vips" "$base.dsc" >/dev/null || ! grep -F " $vips" "$changes" >/dev/null; }; then
    printf 'The libvips source component is required in %s.\n' "$changes" >&2
    exit 1
  fi
fi
debsign --re-sign -k"$BIANBU_UPLOAD_FINGERPRINT" "$changes"
gpg --batch --verify "$changes"
gpg --batch --verify "${changes%_riscv64.changes}.dsc"
dput -c "$project/packaging/community/dput.cf" -s bianbu "$changes"
if [[ "$mode" == upload ]]; then
  dput -c "$project/packaging/community/dput.cf" bianbu "$changes"
fi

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
debsign --re-sign -k"$BIANBU_UPLOAD_FINGERPRINT" "$changes"
gpg --batch --verify "$changes"
gpg --batch --verify "${changes%_riscv64.changes}.dsc"
dput -c "$project/packaging/community/dput.cf" -s bianbu "$changes"
if [[ "$mode" == upload ]]; then
  dput -c "$project/packaging/community/dput.cf" bianbu "$changes"
fi

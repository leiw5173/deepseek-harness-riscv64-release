#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 4 ]]; then
  printf 'Usage: %s VERIFIED_DEB SUITE GPG_SIGNING_KEY SNAPSHOT_DIR\n' "$0" >&2
  exit 2
fi
deb=$(realpath -e -- "$1")
suite=$2
key=$3
target=$(realpath -m -- "$4")
[[ "$suite" == resolute || "$suite" == resolute-preview ]]
[[ "$key" =~ ^[0-9A-Fa-f]{40}$ || "$key" =~ ^[0-9A-Fa-f]{64}$ ]]
test ! -e "$target"
[[ $(dpkg-deb -f "$deb" Package) == deepseek-harness && $(dpkg-deb -f "$deb" Architecture) == riscv64 ]]
version=$(dpkg-deb -f "$deb" Version)
grep -Fxq "Verified installed package $version on riscv64" "$deb.verify.log"
(cd "$(dirname -- "$deb")"; sha256sum --check --strict "$(basename -- "$deb").sha256")
if [[ "$suite" == resolute && "$version" == *~* ]]; then
  printf 'Preview versions belong in resolute-preview.\n' >&2
  exit 1
fi

parent=$(dirname -- "$target")
mkdir -p -- "$parent"
stage=$(mktemp -d "$parent/.apt.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
chmod 0755 "$stage"
component=main
pool="pool/$component/d/deepseek-harness"
distribution="dists/$suite"
binary="$distribution/$component/binary-riscv64"
cd "$stage"
mkdir -p "$pool" "$binary"
install -m 0644 "$deb" "$pool/"
dpkg-scanpackages --arch riscv64 "$pool" /dev/null > "$binary/Packages"
gzip -n -c "$binary/Packages" > "$binary/Packages.gz"
(
  cd "$distribution"
  files=("$component/binary-riscv64/Packages" "$component/binary-riscv64/Packages.gz")
  printf 'Origin: DeepSeek Harness Bianbu builds\nSuite: %s\nCodename: %s\nArchitectures: riscv64\nComponents: %s\nDate: %s\n' \
    "$suite" "$suite" "$component" "$(LC_ALL=C date -u -R)"
  for algorithm in SHA256 SHA512; do
    printf '%s:\n' "$algorithm"
    for path in "${files[@]}"; do
      digest=$("${algorithm,,}sum" "$path")
      printf ' %s %16d %s\n' "${digest%% *}" "$(stat -c %s "$path")" "$path"
    done
  done
) > "$distribution/Release"
gpg --batch --local-user "$key" --digest-algo SHA256 --clearsign \
  --output "$distribution/InRelease" "$distribution/Release"
gpg --batch --local-user "$key" --digest-algo SHA256 --armor --detach-sign \
  --output "$distribution/Release.gpg" "$distribution/Release"
gpg --batch --verify "$distribution/InRelease"
chmod 0644 "$distribution/"{Release,InRelease,Release.gpg}
mv -T -- "$stage" "$target"
printf '%s\n' "$target"

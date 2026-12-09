#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")" && pwd)
if [[ $# != 6 ]]; then
  printf 'Usage: %s RUNTIME NODE_HOME PNPM_HOME UPSTREAM_SHA REVISION OUTPUT_DIR\n' "$0" >&2
  exit 2
fi
runtime=$(realpath -e -- "$1")
node_home=$(realpath -e -- "$2")
pnpm_home=$(realpath -e -- "$3")
upstream=$4
revision=$5
mkdir -p -- "$6"
output=$(realpath -e -- "$6")
node="$node_home/bin/node"

[[ "$upstream" =~ ^[a-f0-9]{40}$ && "$revision" =~ ^[1-9][0-9]*$ ]]
[[ $("$node" -p 'process.arch') == riscv64 ]]
version=$("$node" -p 'require(process.argv[1]).version' "$runtime/node_modules/@deepseek-ai/dsh/package.json")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?$ ]]
deb_version="${version/-/\~}-$revision"
file="deepseek-harness_${deb_version}_riscv64.deb"
if [[ -e "$output/$file" ]]; then
  printf 'Package already exists: %s\n' "$output/$file" >&2
  exit 1
fi

work=$(mktemp -d "$output/.deb-build.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
stage="$work/root"
lib="$stage/usr/lib/deepseek-harness"
doc="$stage/usr/share/doc/deepseek-harness"
install -d "$stage/DEBIAN" "$lib/node/bin" "$lib/pnpm" "$doc" \
  "$stage/usr/bin" "$stage/usr/lib/systemd/user" "$stage/usr/share/applications" \
  "$stage/usr/share/icons/hicolor/scalable/apps"
cp -a --reflink=auto "$runtime/." "$lib/"
install -m 0755 "$node" "$lib/node/bin/node"
cp -a --reflink=auto "$pnpm_home/." "$lib/pnpm/"
test -f "$lib/runtime-bootstrap.mjs"
test -f "$lib/pnpm/bin/pnpm.mjs"
install -m 0644 "$node_home/LICENSE" "$doc/Node.js-LICENSE"
install -m 0644 "$project/licenses/DeepSeek-Harness" "$doc/DeepSeek-Harness-LICENSE"
install -m 0644 "$project/debian/copyright" "$doc/Bianbu-packaging-copyright"
install -m 0644 "$project/debian/copyright" "$doc/copyright"
cat > "$doc/alpha4-compatibility.txt" <<'EOF'
Compatibility test build for dsh-v0.2.3-alpha.4.
The npm entry and loader are 0.1.10 as resolved by the upstream lockfile.
The riscv64 require-builtin binding is built from the public 0.1.9 source
commit a58d3599a2e551d7d706d1ff796c9fd4bbaff63c.
This package is for local validation.
EOF
vips_notices="$lib/node_modules/@img/sharp-libvips-linux-riscv64/README.md"
if [[ -f "$vips_notices" ]]; then
  install -Dm 0644 "$vips_notices" "$doc/third-party/sharp-libvips-NOTICES.md"
  install -m 0644 /usr/share/common-licenses/{GPL-3,LGPL-3} "$doc/third-party/"
fi

install -m 0755 "$project/debian/dsh-launch" "$stage/usr/bin/dsh-launch"
install -m 0755 "$project/debian/dsh-maintainer" "$lib/dsh-maintainer"
install -m 0644 "$project/debian/deepseek-harness.desktop" "$stage/usr/share/applications/"
install -m 0644 "$project/debian/deepseek-harness-web.service" "$stage/usr/lib/systemd/user/"
install -m 0644 "$project/debian/deepseek-harness.svg" "$stage/usr/share/icons/hicolor/scalable/apps/"
for hook in postinst prerm postrm; do
  install -m 0755 "$project/debian/$hook" "$stage/DEBIAN/$hook"
done

cat > "$stage/usr/bin/dsh" <<'SH'
#!/bin/sh
runtime=/usr/lib/deepseek-harness
export PATH="$runtime/node/bin:$PATH"
# The bundled Node 24 SIMD parser misreads HTTP on SpacemiT X100 (nodejs/node#67940).
export UNDICI_NO_WASM_SIMD=1
exec "$runtime/node/bin/node" "$runtime/runtime-bootstrap.mjs" "$@"
SH
cat > "$lib/node/bin/pnpm" <<'SH'
#!/bin/sh
runtime=/usr/lib/deepseek-harness
exec "$runtime/node/bin/node" "$runtime/pnpm/bin/pnpm.mjs" "$@"
SH
chmod 0755 "$stage/usr/bin/dsh" "$lib/node/bin/pnpm"

node_version=$("$node" -p 'process.versions.node')
node_abi=$("$node" -p 'process.versions.modules')
pnpm_version=$("$node" -p 'require(process.argv[1]).version' "$pnpm_home/package.json")
os_codename=$(. /etc/os-release; printf '%s' "$VERSION_CODENAME")
printf '{"upstream_commit":"%s","upstream_version":"%s","debian_version":"%s","architecture":"riscv64","suite":"%s","node":"%s","node_abi":"%s","pnpm":"%s"}\n' \
  "$upstream" "$version" "$deb_version" "$os_codename" "$node_version" "$node_abi" "$pnpm_version" > "$doc/build.json"

size=$(du -sk "$stage/usr" | cut -f1)
read -r maintainer < "$project/debian/maintainer"
[[ "$maintainer" =~ ^[^\<\>]+\ \<[^[:space:]\<\>]+@[^[:space:]\<\>]+\>$ ]]
cat > "$stage/DEBIAN/control" <<EOF
Package: deepseek-harness
Version: $deb_version
Architecture: riscv64
Maintainer: $maintainer
Section: devel
Priority: optional
Installed-Size: $size
Depends: bash, ca-certificates, libc6, libgcc-s1, libstdc++6, python3, ripgrep, systemd, xdg-user-dirs, xdg-utils, zenity
Recommends: chromium, git
Homepage: https://github.com/deepseek-ai/deepseek-harness
Description: DeepSeek Harness command line and browser interface
 Native riscv64 runtime for Bianbu K3, including the desktop launcher.
EOF
chmod -R go-w "$stage"
python3 "$project/scripts/check-elf.py" "$stage/usr"
dpkg-deb --root-owner-group -Zxz -z3 --build "$stage" "$work/$file"
mv -- "$work/$file" "$output/$file"
(cd "$output"; sha256sum -- "$file" > "$file.sha256")
cp -- "$doc/build.json" "$output/$file.build.json"
printf '%s\n' "$output/$file"

#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")" && pwd)
[[ $# == 1 ]] || { printf 'Usage: %s DEB\n' "$0" >&2; exit 2; }
deb=$(realpath -e -- "$1")
[[ $(dpkg-deb -f "$deb" Package) == deepseek-harness ]]
[[ $(dpkg-deb -f "$deb" Architecture) == riscv64 ]]
expected=$(dpkg-deb -f "$deb" Version)
work=$(mktemp -d "$(dirname -- "$deb")/.verify.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
chmod 0700 "$work"
mkdir "$work/dpkg" "$work/profile"
tar -C /var/lib/dpkg --exclude=./lock --exclude=./lock-frontend --exclude=./triggers/Lock -cf - . |
  tar -C "$work/dpkg" --no-same-owner -xf -

old=$(dpkg-query -W -f='${Version}' deepseek-harness 2>/dev/null || :)
if [[ -n "$old" ]]; then
  dpkg --compare-versions "$old" lt "$expected"
  printf 'Testing upgrade from %s to %s\n' "$old" "$expected"
else
  printf 'Testing fresh installation of %s\n' "$expected"
fi
printf 'preserve-me\n' > "$work/profile/workspace-marker"

# Namespace root maps to the invoking user. Give it writable copies of the
# package's directory entries while retaining installed files as the lower layer.
previous="$work/lower"
mkdir -p "$previous/usr"
runtime_mount=()
if [[ "$old" == '0.3.0~rc.1-1' && ! -x /usr/lib/deepseek-harness/node ]]; then
  # RC.1 installed root-only directories. Recreate the lower layer from its
  # verified archive so the unprivileged worker can still test this upgrade.
  archive="$project/deepseek-harness_${old}_riscv64.deb"
  printf '%s  %s\n' be26e554fbf15680d365f85b2ab38f5d9c31e250e870eb8509dedce5577de0fc "$archive" |
    sha256sum --check --strict
  dpkg-deb --extract "$archive" "$previous"
  # A stacked overlay still looks up children in the inaccessible host layer.
  # Give dpkg the writable replica directly, hiding that layer completely.
  runtime_mount=(--bind "$previous/usr/lib/deepseek-harness" /usr/lib/deepseek-harness)
elif [[ -n "$old" ]]; then
  dpkg-query -L deepseek-harness | sed -n 's|^/usr/|usr/|p' |
    rsync -a --no-owner --no-group --files-from=- / "$previous/"
fi
umask 022
dpkg-deb --fsys-tarfile "$deb" | tar -tf - | while IFS= read -r entry; do
  case "$entry" in
    ./usr/*/)
      [[ "$entry" != *'/../'* && "$entry" != *'/./'* ]] || exit 1
      mkdir -p -- "$previous/${entry#./}"
      ;;
  esac
done

# Keep /var private and mount only the copied package database inside it.
# The installation log goes in the writable test profile.
bwrap --unshare-user --uid 0 --gid 0 --unshare-pid --unshare-net \
  --ro-bind / / --dev /dev --proc /proc --tmpfs /tmp --tmpfs /run \
  --tmpfs /home --tmpfs /root --tmpfs /srv --tmpfs /mnt --tmpfs /media \
  --ro-bind "$deb" /tmp/package.deb --ro-bind "$project/scripts/check-web.py" /tmp/check-web.py \
  --overlay-src /usr --overlay-src "$previous/usr" --tmp-overlay /usr \
  "${runtime_mount[@]}" \
  --overlay-src /etc --tmp-overlay /etc \
  --tmpfs /var --dir /var/log --bind "$work/dpkg" /var/lib/dpkg \
  --bind "$work" "$work" --chdir "$work" --setenv HOME "$work/profile" \
  --setenv DSH_HOME "$work/profile" --setenv CI true --unsetenv UNDICI_NO_WASM_SIMD -- \
  bash -euo pipefail -c '
    deb=$1; expected=$2; smoke=$3
    dpkg --log "$HOME/dpkg.log" --install "$deb"
    test "$(dpkg-query -W deepseek-harness | cut -f2)" = "$expected"
    test "$(cat "$DSH_HOME/workspace-marker")" = preserve-me
    # Namespace root can read private files even when a desktop user cannot.
    blocked=$(find /usr/lib/deepseek-harness \( -type d ! -perm -005 -o -type f ! -perm -004 -o -type f -perm -100 ! -perm -001 \) -print -quit)
    if [[ -n "$blocked" ]]; then
      echo "Runtime path inaccessible to desktop users: $blocked" >&2
      exit 1
    fi
    test -x /usr/lib/deepseek-harness/node/bin/node
    echo "Verified runtime permissions for desktop users"
    version=$(dsh --version)
    test "${version/-/\~}-${expected##*-}" = "$expected"
    test "$(/usr/lib/deepseek-harness/node/bin/node -p "process.arch")" = riscv64
    test "$(grep -F -x Exec=/usr/bin/dsh-launch /usr/share/applications/deepseek-harness.desktop)" = Exec=/usr/bin/dsh-launch
    if command -v desktop-file-validate >/dev/null; then
      desktop-file-validate /usr/share/applications/deepseek-harness.desktop
    fi
    dsh web --host 127.0.0.1 --port 35245 --no-open > web.log 2>&1 &
    server=$!
    trap '\''kill "$server" 2>/dev/null || :; wait "$server" 2>/dev/null || :'\'' EXIT
    python3 "$smoke" web.log 35245 "$server"
  ' verify /tmp/package.deb "$expected" /tmp/check-web.py

printf 'Verified installed package %s on riscv64\n' "$expected"

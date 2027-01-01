#!/bin/sh
# Usage: scripts/package-linux.sh aarch64 target/.../release/abox dist
set -eu
arch=${1:?architecture}
binary=${2:?binary}
out=${3:-dist}
case "$arch" in x86_64|aarch64) ;; *) exit 2 ;; esac
name=abox-linux-$arch
mkdir -p "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
dir="$tmp/$name"
mkdir -p "$dir"
install -m755 "$binary" "$dir/abox"
install -m755 deploy/linux/install.sh "$dir/install.sh"
install -m755 deploy/linux/uninstall.sh "$dir/uninstall.sh"
install -m755 deploy/linux/get.sh "$dir/get.sh"
install -m755 deploy/linux/manage.sh "$dir/manage.sh"
cp deploy/linux/Dockerfile deploy/linux/compose.yaml deploy/linux/abox.service config/client.example.toml docs/linux.md LICENSE "$dir/"
hash() {
    if command -v sha256sum >/dev/null; then sha256sum "$@"; else shasum -a 256 "$@"; fi
}
(cd "$dir" && hash abox abox.service install.sh uninstall.sh get.sh manage.sh >SHA256SUMS)
COPYFILE_DISABLE=1 tar --format=ustar -czf "$out/$name.tar.gz" -C "$tmp" "$name"
(cd "$out" && hash "$name.tar.gz" >"$name.tar.gz.sha256")

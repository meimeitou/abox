#!/bin/sh
# Standalone bootstrap. Use only the upstream repository and verify the archive before extraction.
set -eu
umask 077
case "$(uname -m)" in
    x86_64|amd64) arch=x86_64 ;;
    aarch64|arm64) arch=aarch64 ;;
    *) echo '需要 x86_64 或 ARM64 Linux' >&2; exit 2 ;;
esac
[ "$(uname -s)" = Linux ] || exit 2
repo=https://github.com/meimeitou/abox/releases
case "${1:-latest}" in
    latest) base="$repo/latest/download" ;;
    *) version=${1#v}
       printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || exit 2
       base="$repo/download/v$version" ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
pkg=abox-linux-$arch
for file in "$pkg.tar.gz" "$pkg.tar.gz.sha256"; do
    curl --proto '=https' --proto-redir '=https' -fLsS --retry 3 -o "$file" "$base/$file"
done
hash=$(awk 'NR==1 {print $1}' "$pkg.tar.gz.sha256")
printf '%s\n' "$hash" | grep -Eq '^[a-f0-9]{64}$'
printf '%s  %s\n' "$hash" "$pkg.tar.gz" | sha256sum -c -
tar -xzf "$pkg.tar.gz"
if [ -t 0 ] && [ ! -e "$HOME/.config/abox/client.toml" ]; then
    "$pkg/install.sh" --setup
else
    "$pkg/install.sh"
fi

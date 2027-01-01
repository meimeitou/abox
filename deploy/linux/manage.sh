#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
case "$1" in
    update) exec "$here/get.sh" "${2:-latest}" ;;
    check-update)
        current=$("$HOME/.local/bin/abox" --version)
        tag=$(curl --proto '=https' --proto-redir '=https' -fsSL -o /dev/null -w '%{url_effective}' https://github.com/meimeitou/abox/releases/latest)
        echo "$current · 最新版本 ${tag##*/}" ;;
    rollback)
        [ -x "$here/previous" ] || { echo '没有可回退的版本' >&2; exit 1; }
        exec "$here/install.sh" "$here/previous" ;;
    uninstall) exec "$here/uninstall.sh" ;;
    *) exit 2 ;;
esac
